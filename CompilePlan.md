# CompilePlan: compile Compost templates to Perl closures

Design plan for compiling templates to generated Perl subroutines, in
the style of Template Toolkit 2 (`Template::Directive`
+ `Template::Document` + `Template::Provider`, in `~/ref/Template2/`).

The compiled backend runs **in parallel** with the bytecode
interpreter, not as a drop-in replacement. Both stay available behind
`compiler => 'perl' | 'bytecode'`. The bytecode engine is dropped only
if compiled templates prove superior (phase 6 is conditional).

Status: design only. No code has been written yet.

## 1. Goal

Compile a parsed template to a Perl subroutine, `eval`/`require` it
once, and run the resulting closure on every request. Drop the
per-instruction interpreter loop from the hot path.

Success looks like:

- `Compost::Template->run` calls a compiled coderef, not
  `_process_commands`.
- Identical output and error behaviour to the current engine
  (full `t/Compost-Template.t` suite passes unchanged under both
  backends).
- Compiled templates are cached in memory and on disk as Perl source.
- Large speed-up on loop/variable-heavy templates (target: 3x or more
  versus current bytecode interpreter; TT2 saw a similar jump when it
  moved from parse-tree caching to Perl compilation).
- Primary consumer is `../Compost-Engine` (PSGI widget framework):
  many tiny widget templates, frequent htmx fragment re-renders,
  `die_on_bad_params => 0`, `loop $children` over pre-rendered HTML
  scalars. Benchmarks and fast paths target that shape first.

## 2. Background

### Current engine

```
Template text -> Parser.pm -> bytecode array (_STACK)
                                   |
                                   v
                         cache file (V,2 + DELIMITER records)
                                   |
                                   v
              Output <- Runtime.pm interpreter (_process_commands)
```

Each instruction is `[ $debug, $op, $jump, @payload ]` (see
`ENGINE.txt`, `Constants.pm`). At runtime every instruction pays:

- dispatch through `@opmap` / `@blockmap` / `@testmap`
- a recursive `_process_commands` call per block and per loop iteration
- a fresh `$state` hash and a temporary output array + `join` per nested block
- hash copying of every loop item (`_wrap_anon_item`) plus 9 magic-var
  writes per iteration (`_set_loop_vars`)

`Compost::Template->new` re-reads the disk cache and rebuilds the
instruction array on every construction. There is no in-memory
compiled-template cache.

### Template Toolkit 2 (reference implementation)

- `Template::Directive` (`~/ref/Template2/lib/Template/Directive.pm`)
  walks the parse tree and emits Perl source for a closure:
  `sub { my $context = shift; my $stash = $context->stash; my $output = ''; ... }`.
  Literals become `$output .= '...'`, `IF` becomes native `if/elsif/else`,
  `FOREACH` becomes a native `while` loop.
- `Template::Document` (`Document.pm:87`) `eval`s that source once into
  `_BLOCK` (and `_DEFBLOCKS`).
- `Template::Provider` keeps compiled documents in an in-memory LRU
  (`LOOKUP`) and optionally writes them as `.pm` files loaded with
  `require` (`Provider.pm:625-656`), invalidating on source mtime.
- Even after codegen, TT2 still calls `$stash->get(...)` per lookup,
  which is why it also ships `Template::Stash::XS` (`xs/Stash.xs`).

Compost is a smaller language than TT2 (no virtual methods, no
assignment, no arbitrary Perl, pre-split variable paths), so codegen
can go further: simple lookups become plain hash access with no
stash method call at all.

## 3. Non-goals

- No XS / Inline::C in this work. Optional later, after measuring
  (same role as `Template::Stash::XS`).
- No new template syntax. Existing tags, scopes, filters, macros,
  inheritance, magic variables all keep their current semantics.
- No change to `bin/compost-lint.pl` (it only parses; it never runs).
- No attempt to support taint mode in generated caches (document it;
  same as TT2 which untaints with a warning).

## 4. Target architecture

```
Template text -> Parser.pm -> bytecode array (_STACK)     [unchanged]
                                   |
                                   v
                        Compost::Template::CodeGen
                                   |
                                   v
                    Perl source (string) for one or more subs
                                   |
                    +--------------+--------------+
                    v                             v
              eval in memory                write .pm cache
                    |                             |
                    +------------- require -------+
                                   |
                                   v
                     coderef(s) in memory cache
                                   |
                                   v
              Output <- $run->($self, $pa, $scope_stack)
```

The bytecode array stays the single intermediate representation.
The parser, the linter, and cache metadata do not change shape;
only the back end does.

### Why codegen from bytecode (not from the parse walk)

| | codegen from `_STACK` | codegen at parse time (TT2 style) |
|---|---|---|
| Parser changes | none | every `_do*` emits Perl strings |
| IR | one (bytecode) | bytecode would die or diverge |
| Linter / debug dump | keeps working | needs a second path |
| Control flow | must be recovered from jump targets | already structured |
| Risk | low | high |

Recovering structured control flow from the existing jumps is
straightforward because the parser already emits well-formed
STARTBLOCK/ENDBLOCK pairs with known targets (`_doIf`, `_doLoop`,
`_doMacro` all tidy jumps to absolute positions). Phase 1 does this
recovery once in `CodeGen.pm`; if it ever becomes a burden we can
revisit parse-time codegen.

## 5. Generated code shape

One compiled template becomes one package containing a `run` sub plus
named subs for macros and block bodies. Example output for:

```
Hello <% $name %>.
<% loop $items %>[<% $title %>]<% /loop %>
```

```perl
# Compost::Template compiled source v3
package Compost::Template::Compiled::a1b2c3;

use strict;
use warnings;

our %MACROS;
our %BLOCKS;         # inheritance block bodies (coderefs)
our %PARENT_BLOCKS;  # parent bodies for <super>
our %META;           # filename, includes, config -> cache invalidation

%META = (
    filename => 'hello.tmpl',
    includes => [],
    config   => { ... },
);

sub run {
    my ( $self, $pa, $scope_stack ) = @_;
    my $out = '';

    # line 1 "hello.tmpl"
    $out .= 'Hello ';
    $out .= Compost::Template::Runtime::_gen_var(
        $self, $pa, $scope_stack, 'name', [ 'name' ], SCOPE_LOCAL, 0, 'hello.tmpl:1'
    );
    $out .= ".\n";

    # line 2 "hello.tmpl"
    {
        my $list = ...;  # $items lookup
        my $total = @$list;
        for my $i ( 0 .. $#$list ) {
            my $item = Compost::Template::Runtime::_gen_wrap_item( $list->[$i] );
            Compost::Template::Runtime::_gen_set_loop_vars( $item, $i, $total );
            my $pa = $item;
            my $scope_stack = [ @$scope_stack, $pa ];
            $out .= '[';
            $out .= Compost::Template::Runtime::_gen_var( ... 'title' ... );
            $out .= ']';
        }
    }

    return $out;
}

1;
```

Notes:

- `$out` is a string, appended with `.=`. No array buffer, no `join`.
- Control flow (`if`, `loop`, `map`, `switch`) is native Perl.
  No recursive "process a block body" call.
- Lexicals `$pa` and `$scope_stack` shadow in nested scopes exactly
  the way `_process_commands` passes new `$pa` / `$scope_stack` today.
- `#line 12 "foo.tmpl"` directives are emitted before statements so
  `die` in helpers reports template file:line (see section 10).
- Macros are closures over `%MACROS` so they can recurse:

  ```perl
  $MACROS{walk} = sub {
      my ( $self, $pa, $scope_stack ) = @_;
      my $out = '';
      ...
      $out .= $MACROS{walk}->( $self, \%child_pa, $scope_stack );
      ...
      return $out;
  };
  ```

  Parameter binding is done in generated code (parameter lists are
  known at compile time), not in a generic runtime binder.

## 6. Codegen mapping

Walk `_STACK` (or a rebased body array) with a cursor. For each op:

| Op / block | Generated Perl |
|---|---|
| `OP_DATA` | `$out .= <escaped literal>;` |
| `OP_VAR` simple local (`$foo`, no filters) | `$out .= <inline lookup>;` (see 6.1) |
| `OP_VAR` with path / filters / escapes | `$out .= _gen_var(...);` then filters applied inline or via `Format->format` |
| `OP_PRINTF` | `$out .= sprintf( <format>, @args );` |
| `OP_CALL` static macro name | `$out .= $MACROS{name}->( $self, \%args, $scope_stack );` |
| `OP_CALL` static non-macro | `$out .= $self->{_CALLS}{name}->( @args );` |
| `OP_CALL` dynamic (`<% call $cb %>`) | `$out .= _gen_call( $self, $pa, ... );` |
| `BLOCK_IF` / `BLOCK_NOTIF` + elsif/else | native `if ( cond ) { ... } elsif ( cond ) { ... } else { ... }` |
| `BLOCK_LOOP` | `for my $i ( 0 .. $#$list ) { ... }` with wrapper + magic vars |
| `BLOCK_RANDOM` | pick index once, run body once |
| `BLOCK_MAP` | `{ my $pa = $varref; my $scope_stack = [...]; ... }` |
| `BLOCK_FORMAT` | `{ my $chunk = do { my $out = ''; ...; $out }; $out .= Format->format($chunk, ...); }` |
| `BLOCK_STATE` | `if ( $state =~ m/^$pat$/ ) { ... }` |
| `BLOCK_DICE` | `$out .= _gen_dice( '<expr>' );` |
| `BLOCK_BLOCK` | `if ( my $cb = $self->{_BLOCK_BODIES}{$name} ) { $out .= $cb->(...) } else { ...default... }` |
| `OP_SUPER` | `$out .= $self->{_SUPER_BODY}->( $self, $pa, $scope_stack ) if $self->{_SUPER_BODY};` |
| `OP_FINISH` | (end of generated sub) |
| `OP_CONFIG`, `OP_EXTENDS` | metadata only; not codegen |

### 6.1 Variable lookup strategy

Three tiers, applied per `OP_VAR`:

1. **Fast inline** — SCOPE_LOCAL, single-part name, no filters, no
   escapes, `die_on_bad_params` path can be a simple ternary:

   ```perl
   $out .= exists $pa->{name} ? $pa->{name}
        : _gen_missing( $self, 'name', 'hello.tmpl:3' );
   ```

   Known magic names compile to the loop lexicals (see 6.2).

2. **Helper with pre-split path** — everything else with a known path
   (`$a.b.c`): keep using the existing `_get_var` walk, now called from
   generated code with the parts array. Correctness first; can be
   inlined into chained hash lookups later.

3. **Legacy/odd cases** (`$_`, `$.var`, `$..var`, `-shrug`, filters,
   dynamic call names) go through helpers in `Runtime.pm` so error
   strings and edge cases stay identical.

### 6.2 Loop body

Keep today's semantics, minus the cost:

- **Scalar items whose body only uses `$_`** (the Engine's
  `loop $children` pattern) skip `_wrap_anon_item` entirely:
  `$out .= $item` and no per-iteration hash. Highest-value Engine
  fast path.
- `_gen_wrap_item` flatten-copies a HASH item to
  `{ %$item, __anon__ => $item }` (documented behaviour: `$_` is
  the original ref, bare keys work, magic vars do not pollute user data).
  Phase 3 may skip the copy when the body provably does not use `$_` or
  magic vars.
- Magic vars: bind `__count__`, `__index__`, `__total__`, `__first__`,
  `__last__`, `__inner__`, `__outer__`, `__even__`, `__odd__` as
  **lexicals** in the loop prologue and let lookup tier 1 read them.
  Also write them onto the wrapper as today so `map`/`$_` edge cases
  keep working.

### 6.3 Tests (`if` / `elsif` / `when`)

Preserve `_get_test` semantics exactly:

- truthiness test for `$var` (0 is false — see `_testDefined`)
- string comparison operators (`eq`, `gt`, `ge`, `lt`, `le`) — not numeric
- `!=` compiles to `!( eq )` as today

Emit plain Perl expressions from the `TEST_*` payload.

## 7. Generated module interface

Cache files are complete Perl packages:

```perl
package Compost::Template::Compiled::<digest>;

our %MACROS;         # name => sub ($self, \%args, $scope_stack) -> string
our %BLOCKS;         # name => sub ($self, $pa, $scope_stack) -> string
our %PARENT_BLOCKS;  # name => sub ($self, $pa, $scope_stack) -> string
our %META;           # filename, includes[], config{}

sub run { my ($self, $pa, $scope_stack) = @_; ... return $out; }

1;
```

`Compost::Template` binds these after load:

- `$self->{_RUN}`          -> `\&{"${pkg}::run"}`
- `$self->{_MACROS}`       -> `\%{"${pkg}::MACROS"}`
- `$self->{_BLOCK_BODIES}` -> `\%{"${pkg}::BLOCKS"}`
- `$self->{_PARENT_BLOCK_BODIES}` -> `\%{"${pkg}::PARENT_BLOCKS"}`

`run()` becomes:

```perl
sub run {
    my $s = shift;
    my $out = $s->{_RUN}->( $s, $s->{_PARAMS}, [] );
    $s->{_PARAMS} = {};
    return $out;
}
```

Inheritance, `super`, and macros all operate on coderefs instead of
bytecode body arrays. `Parser.pm`'s body extraction (`_doBlock`,
`_doMacro`) stays as-is: it produces rebased instruction arrays which
CodeGen compiles into the named subs.

## 8. Caching

### 8.1 In-memory

`Compost::Template` keeps a process-wide cache:

```perl
my %COMPILED;   # cache_path or template key -> { coderef, pkg, meta, stamp }
```

`new()` consults this before touching disk. Invalidation compares
`stamp` (and include mtimes from `%META`) exactly as `_read_cache` does
now. Start simple (plain hash); an LRU is optional later
(TT2's Provider uses a doubly linked list — not needed yet).

### 8.2 On disk

- Cache content becomes **Perl source**, not DELIMITER records.
- Filename: same `cache` / `cache_dir` options as today, extension
  `.pm` (or keep the configured name and detect format by header).
- Header line: `# Compost::Template compiled source v3`.
- `CACHE_VERSION` bumps to 3. Old `V,2` caches must fail the version
  check and recompile (existing `_read_cache` behaviour, reused).
- Loading: `require` the file (absolute path, zap `%INC` first —
  same trick as `Template::Provider::_load_compiled`,
  `Provider.pm:625-656`). Fall back to `eval` of the source string if
  `require` is undesirable for in-memory-only templates.
- Invalidation: mtime of the cache file vs all `%META{includes}` files
  (same rule as today).

### 8.3 In-memory-only templates

`Compost::Template->new( template => \$text )` skips disk entirely:
CodeGen emits source, `eval` it, store the coderef in `%COMPILED`
under a synthetic key.

## 9. Runtime helpers

`Compost::Template::Runtime` keeps its helper functions and gains a
small `_gen_*` surface used only by generated code:

| Helper | Role |
|---|---|
| `_gen_var` | path lookup + escapes + filters + missing-var policy |
| `_gen_missing` | `die_on_bad_params` / `-shrug` handling |
| `_gen_wrap_item` / `_gen_set_loop_vars` | loop item wrapper + magic vars |
| `_gen_call` | dynamic `call` (macro or `set_call` callback) |
| `_gen_dice` | dice rolls |
| `_gen_state_match` | state block matching (keeps `_make_match` semantics) |

The interpreter (`_process_commands`, `@opmap`, `_block*`) stays in
place as a supported parallel backend behind `compiler => 'bytecode'`.
It is removed only if compiled templates prove superior (phase 6,
conditional).

Escape/format work stays in `Misc.pm` and `Format.pm` unchanged.

## 10. Safety and escaping

Generated Perl must never contain raw template text as code.

- Literals: emit single-quoted strings with `'` and `\` escaped
  (same idea as `Template::Directive::text` / `_squote`).
- Identifiers (variable names, filter names, macro names, block names,
  format names) are already restricted to `\w+` / `$\w+` at parse time.
  They are emitted only as hash keys or after that validation.
- State patterns come from `_make_match`; they are emitted as escaped
  string literals and interpolated into `m/^$pat$/` exactly as the
  interpreter does now — not as raw `qr//` source.
- The sandbox guarantee ("no arbitrary Perl in templates") is
  preserved: codegen only ever emits a fixed set of constructs from
  validated fields. Template authors still cannot write Perl.
- Cache files are executable Perl. The cache directory must be
  writable only by the application (same trust model as TT2's
  `COMPILE_DIR`). Document this in README/POD.

## 11. Error reporting

- Emit `#line N "file.tmpl"` before each generated statement group so
  `die` inside helpers shows template locations.
- Keep `_linenum` / `_debug` messages byte-identical where tests
  assert on them.
- If `eval` of generated source fails, write the source to a debug
  file (e.g. `$cache.failed.pl`) and die with that path, so codegen
  bugs are inspectable.

## 12. Public API changes

Minimal and additive:

- New constructor option `compiler`:
  - `'perl'` (default, once stable) — codegen path
  - `'bytecode'` — existing interpreter, kept in parallel as a
    supported backend (not a deprecated fallback)
- No change to `param`, `run`, `reply`, `set_call`, `set_state`,
  `match`, `Factory`.
- `CACHE_VERSION` 3 documented in README/POD/ENGINE.txt.

## 13. Migration phases

Each phase lands with the full test suite green and the parity gates
(section 14) satisfied.

| Phase | Deliverable |
|---|---|
| 0 | Benchmark harness (`bench/bench.pl`) + **Engine-shaped** baselines (see 13.1): bytecode vs TT2 |
| 1 | `Compost::Template::CodeGen` — bytecode to Perl source; `eval` and run under `compiler => 'perl'`; no caching yet |
| 2 | Disk cache (`.pm` + `require`) and in-memory `%COMPILED`; version bump to 3 |
| 3 | Fast paths in Engine order: (a) scalar-`$_` children loop with no wrapper, (b) inline simple local lookups + literal `.=` tail, (c) loop lexicals for magic vars, (d) skip `_wrap_anon_item` copy when unused |
| 4 | Error parity: `#line` directives, failed-source dump, test asserts on messages |
| 5 | Make `compiler => 'perl'` the default; keep `'bytecode'` as a parallel backend |
| 6 (conditional) | Remove the interpreter (`_process_commands`, `@opmap`, `_block*`) **only if** compiled templates prove superior (Phase 0 numbers + Engine rollout); otherwise both backends stay |
| 7 (optional) | Re-benchmark; only if helpers dominate profiles, consider an optional XS accelerator like `Template::Stash::XS` (unlikely for the Engine's tiny-template workload) |

### 13.1 Engine-shaped Phase 0

`../Compost-Engine` is a PSGI widget framework: a page is a tree of
small `.tmpl` widgets rendered bottom-up; htmx re-renders fragments.
The Engine caches one `Compost::Template` object per widget
(`Renderer::_get_template`), so `new()`/cache load is cold-path; the
hot path is `param` + `run` on short templates.

`bench/bench.pl` must measure (bytecode vs codegen vs TT2):

1. **Widget tree** — Page→Header/Nav/Main→Card/Content/Footer shape:
   mostly literals, a few vars, `loop $children` over pre-rendered
   HTML strings, `loop $items` over small hashes (Nav).
2. **Fragment re-render** — one leaf widget (`run` on a cached template
   object) in a tight loop; the htmx path.
3. **Scalar-children loop** — N items, body is only `<% $_ %>`; this
   is the wrapper-cost benchmark.
4. **Hash-rows loop** — small hash items with `$_`/bare keys (Nav, lists).
5. **Nested if/var** — dotted-path tests (`if $user.name`) and simple
   output with `die_on_bad_params => 0`.

Record numbers in the PR/notes before claiming speed-up. Do not use
Munrom/bookmarks as the primary target; it is not the Engine workload.

## 14. Testing and parity gates

- Run `t/Compost-Template.t` unchanged against both compilers during
  phases 1–5 (`COMPILER=bytecode|perl` env override is enough).
- New tests:
  - generated source compiles (`eval` clean) for every `t/data/*.tmpl`
  - cache round-trip: compile, reload from `.pm`, identical output
  - cache invalidation on include mtime change
  - macro recursion output identical to bytecode backend
  - inheritance/`super` output identical
  - literal escaping: templates containing `$`, `@`, `\`, quotes
- Keep `podchecker` and `bin/compost-lint.pl` green.

### 14.1 Parity gates (required before `compiler => 'perl'` default)

These match `../Compost-Engine`'s render contract. A failing gate is a
release blocker, not a warning.

| Gate | Requirement |
|---|---|
| Missing params | `die_on_bad_params => 0` (Engine `Renderer.pm`) renders blank and continues; `=> 1` dies with `undefined var '$name'` |
| Missing path | A missing key at **any** depth of `$a.b.c` is `undef` — never a mid-walk die (v0.6.1 semantics). `if`/`unless`/`when` treat it as false |
| Dotted tests | `<% if $user.name %>`, `<% if $user.id = 3 %>`, `<% switch $user.role %>` behave exactly as bytecode |
| Scalars in loop | `loop` over HTML strings with `<% $_ %>` output matches byte-for-byte |
| Truthiness | `0` and `''` are false in tests; string compare (`eq`/`gt`/…) not numeric |
| `$_` / `__anon__` | HASH loop items: `$_` is the original ref, bare keys work, magic vars stay off user data; `__anon__` reserved |
| `map` | HASH-only context switch; arrays die with the `use loop for arrays` message |
| `allow_dump` | `dump` banned at parse time when `allow_dump => 0`; other filters unaffected |
| Output join | Final output is one string; no trailing-newline or buffer artifacts |

Engine rollout: the two backends run in parallel. Keep
`compiler => 'bytecode'` available through at least one Engine release
as a supported option; flip the default only after Phase 0 numbers and
these gates pass under both backends. Drop the bytecode engine only if
compiled templates prove superior in practice.

## 15. Performance notes

Where the time goes today (all in `Runtime.pm`):

- dispatch + sub call per instruction
- `_process_commands` recursion per block/loop body
- temporary output arrays + `join` per nested block
- `_wrap_anon_item` hash copy + 9 hash writes per loop iteration
- `_read_cache` parse of every instruction on every `new()`

Codegen removes all five from the steady state. Expect the largest
gains on templates that are mostly literals, variables, and loops —
exactly the TT2 v1 (parse tree) to v2 (Perl compile) case.

For `../Compost-Engine` the win is **many small renders**, not one hot
loop: scalar-`$_` children (no wrapper), tight literal/`var` appends,
and no per-block recursion. XS is a poor fit unless profiles say
otherwise.

Filters/formats stay hash-dispatched through `Format.pm`; they will
bound speed-up on format-heavy templates until/unless special-cased.

Phase 0 must record numbers before we claim anything.

## 16. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Subtle semantic drift (truthiness, string compare, undef, `0`) | lock behaviour with the full test suite and the parity gates (14.1); run both backends until phase 6 |
| Codegen emits invalid Perl | `eval` failure dumps source to a file; phase 4 tests compile every fixture |
| Jump-structure recovery bugs (if/elsif, loops) | derive structure only from parser-emitted jump pairs; add fixtures for nested if/loop/switch/map |
| Cache dir is executable Perl | document permissions; version header; refuse to load caches not matching `^# Compost::Template compiled source v3` |
| `eval`/`require` cost on first compile | amortised by in-memory + disk cache (same as TT2) |
| Long-running process memory growth | `%COMPILED` keyed by cache path, bounded by number of templates |

## 17. Open questions (decide before Phase 1)

1. **Disk cache filename** — keep the caller-supplied `cache` path
   (whatever it is) and write Perl into it, or force a `.pm` suffix?
   Recommendation: honour `cache` as given; detect format by header.
2. **Default flip timing** — switch the default to `compiler => 'perl'`
   at phase 5 in the same release as the cache bump, or one release
   later? Recommendation: same release as `CACHE_VERSION` 3, with
   `'bytecode'` still available as a parallel backend.
3. **Failed-source dump location** — beside the cache file, or in
   `File::Spec->tmpdir`? Recommendation: beside the cache file.

## 18. Files touched (expected)

| File | Change |
|---|---|
| `lib/Compost/Template/CodeGen.pm` | **new** — bytecode to Perl source |
| `lib/Compost/Template/Runtime.pm` | add `_gen_*` helpers; interpreter stays until/unless phase 6 |
| `lib/Compost/Template.pm` | load/cache compiled subs; `compiler` option; `run` dispatch |
| `lib/Compost/Template/Constants.pm` | `CACHE_VERSION` 3 |
| `lib/Compost/Template/Parser.pm` | unchanged (bytecode still emitted) |
| `t/Compost-Template.t` | dual-backend runs + new cache/escaping tests |
| `bench/bench.pl` | **new** — phase 0 harness |
| `README.md`, `ENGINE.txt`, `lib/Compost/Template.pod` | document compiler + cache format |
| `VERSION` | bump |

## 19. Reference map (TT2)

| Concern | TT2 file |
|---|---|
| Emit Perl from parse tree | `~/ref/Template2/lib/Template/Directive.pm` (`template`, `if`, `foreach`, `text`) |
| `eval` into coderef | `~/ref/Template2/lib/Template/Document.pm:64-108` |
| Memory + disk cache, `require` | `~/ref/Template2/lib/Template/Provider.pm:433-510`, `625-656` |
| Optional XS hotspot later | `~/ref/Template2/xs/Stash.xs`, `xs/README` |
