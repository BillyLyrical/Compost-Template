# Compost::Template v0.6.1

A Perl templating engine. Originally written in 2005, updated and
modernized for current Perl (5.14+).

Templates are compiled to a simple bytecode format, then either
interpreted or compiled again to a Perl sub (the default). Useful for
web templating, text generation, or any job that benefits from a clean
template syntax.

## Overview

Compost::Template is a pre-compiled template engine for Perl.
Templates are compiled to a flat instruction array, cached to disk,
and run at runtime. By default that array is compiled to Perl
(`compiler => 'perl'`); `compiler => 'bytecode'` keeps the interpreter.
The design prioritizes three things:

| | |
|---|---|
| **Speed** | compile once, run many; no parsing at runtime |
| **Safety** | sandboxed execution; no arbitrary Perl in templates |
| **Simplicity** | minimal surface area; easy to audit and extend |

The engine has two phases:

```
Template Text → [Parser.pm] → Bytecode Array
                                     ↓
                                 [Cache] ← serialize to disk
                                     ↓
Output String ← [Perl sub or Runtime.pm] ← Bytecode Array
```

These phases are completely separated. A compiled template can be
cached and reused across requests without re-parsing.

## Features

- `<% if %>` / `<% elsif %>` / `<% else %>` / `<% unless %>` (dotted paths like `<% if $user.name %>`; missing keys are false)
- `<% loop $list %>` with `__count__`, `__index__`, `__total__`, `__first__`, `__last__`, `__inner__`, `__outer__`, `__even__`, `__odd__`
- `<% random $list %>` picks a random item from a list
- `<% dice 2d6+1 %>` rolls dice (`NdS+/-M`) or letter dice (`NdB`, `NdX`, `ndx`, `NdA`, `nda`)
- `<% switch %>` / `<% when %>`
- `<% map $hash %>` context-switch into a hash node
- `<% printf "%08d" $var %>` for padding and formatting
- `<% format upper %>` / `ucfirst` / `lcfirst` / `capitalize` / `reverse` / `repeat` / `center` / `slugify` / `strip_tags` / `truncate_words` / `truncate` / `trim` / `wordwrap` / `text2html`
- `<% $var | filter %>` pipe syntax for chaining filters (including `| dump` for Data::Dumper)
- `<% extends base.tmpl %>` / `<% block name %>` / `<% super %>` for template inheritance
- `<% macro name($params) %>` / `<% call name $args %>` for reusable macros (including recursion over nested hashes)
- `<% call $callback $arg %>` for Perl callbacks
- `<% state Key pattern %>` for regex-matchable state
- `<% $var or $fallback %>` for default values
- Scope chains: `<% $var %>` (local), `<% $.var %>` (global), `<% $..var %>` (parent)
- `<% $__line__ %>` / `<% $__file__ %>` / `<% $__time__ %>` / `<% $__user__ %>` / `<% $__version__ %>`
- Whitespace control with `+%>` and `-%>`
- Template includes with recursion protection
- Compiled cache for performance (Perl sub by default, or bytecode)
- Line-number error reporting
- HTML and URL escaping
- Format names and unclosed blocks checked at compile time
- Cache files carry a version header; mismatches fail cleanly
- Template linter in `bin/compost-lint.pl`
- Editor syntax highlighting for Vim, Geany, VS Code and Sublime Text

## Recursion

Macros can call themselves to walk nested hash trees (e.g. folders
with a `children` list). Pass the child list into the next `call`,
not the whole node — inside `loop` each hash becomes the local scope.
`$_` is the current hash ref when the loop item is a hash, so
`call walk $_` also works. `block` / `extends` are inheritance only,
not for calling fragments. See the macro section of
`perldoc Compost::Template` for a full recipe.

## Quick Start

```perl
use Compost::Template;

my $template = Compost::Template->new(
    filename => 'test.tmpl',
    params   => { name => 'Steve', age => 34 },
);
print $template->run;
```

Given `test.tmpl`:

```
My name is <% $name %>,
I am <% $age %> years old.
```

Output:

```
My name is Steve,
I am 34 years old.
```

## Installation

```sh
perl Makefile.PL
make
make test
make install
```

## Dependencies

- **Runtime:** `File::Spec`, `Path::Tiny`
- **Test-only:** `Test::More`

## Linter

`bin/compost-lint.pl` checks templates without running them:

```sh
perl -Ilib bin/compost-lint.pl templates/*.tmpl
perl -Ilib bin/compost-lint.pl --path views page.tmpl
cat page.tmpl | perl -Ilib bin/compost-lint.pl -
```

Reports syntax errors (including unclosed blocks), undefined
filters, and undefined macros. Options: `--path` (include path,
repeatable), `--verbose` (also report unused macros).

## Editor support

Syntax highlighting for Vim and Geany is in `editors/`;
VS Code / Sublime Text grammar is in `syntaxes/`. See
`editors/README.md` for install notes.

## Documentation

```sh
perldoc Compost::Template
```

## Bug Reports

Email: billy.lyrical@gmail.com

## License

Licensed under the same terms as Perl itself (GPL v1+ or Artistic License 1).

Copyright (C) 2007-2026 Billy Lyrical <billy.lyrical@gmail.com>
