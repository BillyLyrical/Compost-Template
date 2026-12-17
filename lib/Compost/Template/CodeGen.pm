package Compost::Template::CodeGen;

# See Compost::Template.pod and CompilePlan.md.
#
# Walks the bytecode array (_STACK) and emits Perl source for a package
# with a run sub plus named subs for macros and block bodies. The bytecode
# stays the single IR; only the back end changes.

use strict;
use warnings;
use 5.014;

use Compost::Template::Constants qw(:all);

our $VERSION = '0.6.1';

my $PKG_SEQ = 0;

# loop magic vars - bound as lexicals and written onto the item wrapper
my @MAGIC_LOOP = qw(
	__count__ __index__ __total__
	__first__ __last__ __inner__ __outer__
	__even__ __odd__
);
my %IS_MAGIC = map { $_ => 1 } @MAGIC_LOOP;

# names _get_var special-cases - never inline as a plain hash lookup
my %NO_INLINE = map { $_ => 1 } qw( __line__ __file__ __time__ __user__ __version__ );

# -------------------------
# generate( $template ) -> ( $pkg, $source )
#
# $template is a Compost::Template object with _STACK and (optionally)
# _MACROS / _BLOCK_BODIES / _PARENT_BLOCK_BODIES from the parser.
sub generate {
	my ( $class, $t ) = @_;

	my $pkg = 'Compost::Template::Compiled::_c' . ++$PKG_SEQ;

	my $st = {
		t      => $t,
		stack  => $t->{_STACK} || [],
		code   => [],
		indent => 1,
	};

	push @{ $st->{code} }, '# Compost::Template compiled source v3';
	push @{ $st->{code} }, "package $pkg;";
	push @{ $st->{code} }, '';
	push @{ $st->{code} }, 'use strict;';
	push @{ $st->{code} }, 'use warnings;';
	push @{ $st->{code} }, '';
	push @{ $st->{code} }, 'our %MACROS;';
	push @{ $st->{code} }, 'our %BLOCKS;';
	push @{ $st->{code} }, 'our %PARENT_BLOCKS;';
	push @{ $st->{code} }, 'our %META;';
	push @{ $st->{code} }, 'our $SUPER_BODY;';
	push @{ $st->{code} }, '';

	_emit_meta( $st, $t );
	_emit_sub( $st, 'run', $st->{stack}, 'sub run' );

	my $macros = $t->{_MACROS} || {};
	for my $name ( sort keys %$macros ) {
		_emit_macro( $st, $name, $macros->{$name} );
	}

	my $blocks = $t->{_BLOCK_BODIES} || {};
	for my $name ( sort keys %$blocks ) {
		_emit_sub( $st, $name, $blocks->{$name},
			'$BLOCKS{' . _q($name) . '} = sub' );
	}

	my $pblocks = $t->{_PARENT_BLOCK_BODIES} || {};
	for my $name ( sort keys %$pblocks ) {
		_emit_sub( $st, $name, $pblocks->{$name},
			'$PARENT_BLOCKS{' . _q($name) . '} = sub' );
	}

	push @{ $st->{code} }, '';
	push @{ $st->{code} }, '1;';

	return ( $pkg, join( "\n", @{ $st->{code} } ) . "\n" );
}

# -------------------------
# compile( $template ) -> $pkg
#
# Evals the generated source and returns the package name.
# On failure the source is dumped beside the cache file for debugging.
sub compile {
	my ( $class, $t ) = @_;

	my ( $pkg, $src ) = $class->generate( $t );
	my $ok = eval $src;
	if ( $@ or not $ok ) {
		my $err = $@ || 'generated source did not return true';
		my $path = _dump_failed( $t, $src );
		die _fail_message( $err, $path );
	}
	return $pkg;
}

# -------------------------
# emit %META for cache invalidation
sub _emit_meta {
	my ( $st, $t ) = @_;

	my $filename = $t->{CONFIG}{filename} // '';
	my @includes = @{ $t->{_INCLUDE_FILES} || [] };
	my $config   = $t->{CONFIG} || {};

	my $code = $st->{code};
	push @$code, '%META = (';
	push @$code, '    filename => ' . _q($filename) . ',';
	push @$code, '    includes => [ ' . join( ', ', map { _q($_) } @includes ) . ' ],';
	push @$code, '    config   => {';
	for my $k ( sort keys %$config ) {
		next if $k eq 'State';   # runtime state, not config
		my $v = $config->{$k};
		if ( not defined $v ) {
			push @$code, '        ' . _q($k) . ' => undef,';
		}
		elsif ( ref $v eq 'ARRAY' ) {
			push @$code, '        ' . _q($k) . ' => [ ' . join( ', ', map { _q($_) } @$v ) . ' ],';
		}
		elsif ( ref $v ) {
			# skip complex refs (shouldn't happen in CONFIG)
			next;
		}
		else {
			push @$code, '        ' . _q($k) . ' => ' . _q($v) . ',';
		}
	}
	push @$code, '    },';
	push @$code, ');';
	push @$code, '';
}

# ====================================================
# emitters

# -------------------------
# a sub body: my ($self, $pa, $scope_stack) = @_; my $out = ''; ...; return $out;
sub _emit_sub {
	my ( $st, $name, $stack, $header ) = @_;

	my $code = $st->{code};
	push @$code, "$header {";
	$st->{indent} = 2;
	$st->{magic_lex} = 0;
	$st->{anon_lex}  = 0;
	push @$code, '    my ( $self, $pa, $scope_stack ) = @_;';
	push @$code, "    my \$out = '';";
	_emit_range( $st, $stack, 0, scalar @$stack );
	push @$code, '    return $out;';
	push @$code, '};';
	push @$code, '';
	$st->{indent} = 1;
}

# -------------------------
# macro sub: params are bound from the positional argv at the top
sub _emit_macro {
	my ( $st, $name, $macro ) = @_;

	my $params = $macro->{params} || [];
	my $stack  = $macro->{body}   || [];
	my $code   = $st->{code};

	push @$code, "\$MACROS{" . _q($name) . "} = sub {";
	$st->{indent} = 2;
	$st->{magic_lex} = 0;
	$st->{anon_lex}  = 0;
	push @$code, '    my ( $self, $argv, $scope_stack ) = @_;';
	if ( @$params ) {
		my $bind = join ', ',
		 map { _q($params->[$_]) . " => \$argv->[$_]" } 0 .. $#$params;
		push @$code, "    my \$pa = { $bind };";
	}
	else {
		push @$code, '    my $pa = {};';
	}
	push @$code, "    my \$out = '';";
	_emit_range( $st, $stack, 0, scalar @$stack );
	push @$code, '    return $out;';
	push @$code, '};';
	push @$code, '';
	$st->{indent} = 1;
}

# -------------------------
# emit instructions in [ $from, $to )
# Consecutive DATA / inlineable VAR appends are merged into one $out .= ...
sub _emit_range {
	my ( $st, $stack, $from, $to ) = @_;

	my @parts;    # pending [ $ins, $expr ] for a single $out .=
	my $pos = $from;

	my $flush = sub {
		return unless @parts;
		# prefer the first instruction with a real template line (DATA is [0:0])
		my $best = $parts[0][0];
		for my $p ( @parts ) {
			my $db = $p->[0][0] // '';
			if ( $db =~ m/^\[\d+:(\d+)\]$/ and $1 > 0 ) {
				$best = $p->[0];
				last;
			}
		}
		_line( $st, $best );
		_say( $st, "\$out .= " . join( ' . ', map { $_->[1] } @parts ) . ';' );
		@parts = ();
	};

	while ( $pos < $to ) {
		my $ins = $stack->[$pos];
		unless ( defined $ins ) {
			die "CodeGen: missing instruction at $pos";
		}
		my $op = $ins->[1];

		if ( $op == OP_DATA ) {
			my $text = $ins->[3];
			if ( defined $text and length $text ) {
				push @parts, [ $ins, _q( $text ) ];
			}
			$pos++;
			next;
		}

		if ( $op == OP_VAR ) {
			my $expr = _inline_var( $st, $ins );
			if ( defined $expr ) {
				push @parts, [ $ins, $expr ];
			}
			else {
				$flush->();
				_line( $st, $ins );
				_say( $st, "\$out .= Compost::Template::_gen_var( \$self, \$pa, \$scope_stack, "
				 . _q( $ins->[0] ) . ', ' . _payload( $ins ) . ' );' );
			}
			$pos++;
			next;
		}

		$flush->();

		if ( $op == OP_PRINTF ) {
			_line( $st, $ins );
			_say( $st, "\$out .= Compost::Template::_gen_printf( \$self, \$pa, \$scope_stack, "
			 . _q( $ins->[0] ) . ', ' . _payload( $ins ) . ' );' );
			$pos++;
		}
		elsif ( $op == OP_CALL ) {
			_line( $st, $ins );
			_say( $st, "\$out .= Compost::Template::_gen_call( \$self, \$pa, \$scope_stack, "
			 . _q( $ins->[0] ) . ', \%MACROS, ' . _payload( $ins ) . ' );' );
			$pos++;
		}
		elsif ( $op == OP_SUPER ) {
			_line( $st, $ins );
			_say( $st, "\$out .= \$SUPER_BODY->( \$self, \$pa, [] ) if defined \$SUPER_BODY;" );
			$pos++;
		}
		elsif ( $op == OP_STARTBLOCK ) {
			$pos = _emit_block( $st, $stack, $pos, $to );
		}
		elsif ( $op == OP_FINISH ) {
			last;
		}
		elsif ( $op == OP_ENDBLOCK ) {
			die "CodeGen: unexpected ENDBLOCK at $pos";
		}
		else {
			# OP_CONFIG / OP_EXTENDS are parse-time only
			$pos++;
		}
	}
	$flush->();
}

# -------------------------
# one STARTBLOCK construct; returns the position after it
sub _emit_block {
	my ( $st, $stack, $pos, $to ) = @_;

	my $ins       = $stack->[$pos];
	my $blocktype = $ins->[3];
	my $db        = $ins->[0];

	if ( $blocktype == BLOCK_IF or $blocktype == BLOCK_NOTIF ) {
		return _emit_if_chain( $st, $stack, $pos, $to );
	}

	my $end = _match_end( $stack, $pos, $to );
	my $body_from = $pos + 1;
	my $body_to   = $end;

	if ( $blocktype == BLOCK_LOOP ) {
		return _emit_loop( $st, $stack, $ins, $end, $body_from, $body_to );
	}

	if ( $blocktype == BLOCK_RANDOM ) {
		my ( $name, $global ) = _list_name( $ins );
		_line( $st, $ins );
		_say( $st, '{' );
		_say( $st, '    my $item = Compost::Template::_gen_random_item( $self, $pa, $scope_stack, '
		 . _q($db) . ', ' . _q($name) . ", $global );" );
		_say( $st, '    my $pa = $item;' );
		_say( $st, '    my $scope_stack = [];' );
		my ( $save_magic, $save_anon ) = ( $st->{magic_lex}, $st->{anon_lex} );
		$st->{magic_lex} = 0;
		$st->{anon_lex}  = 0;
		_emit_range( $st, $stack, $body_from, $body_to );
		$st->{magic_lex} = $save_magic;
		$st->{anon_lex}  = $save_anon;
		_say( $st, '}' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_MAP ) {
		my ( $name, $global ) = _list_name( $ins );
		_line( $st, $ins );
		_say( $st, '{' );
		_say( $st, '    my $map_pa = Compost::Template::_gen_map_target( $self, $pa, $scope_stack, '
		 . _q($db) . ', ' . _q($name) . ", $global );" );
		_say( $st, '    my $pa = $map_pa;' );
		_say( $st, '    my $scope_stack = [];' );
		my ( $save_magic, $save_anon ) = ( $st->{magic_lex}, $st->{anon_lex} );
		$st->{magic_lex} = 0;
		$st->{anon_lex}  = 0;
		_emit_range( $st, $stack, $body_from, $body_to );
		$st->{magic_lex} = $save_magic;
		$st->{anon_lex}  = $save_anon;
		_say( $st, '}' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_FORMAT ) {
		my $format = $ins->[4];
		my @fargs  = @{ $ins }[ 5 .. $#$ins ];
		_line( $st, $ins );
		_say( $st, '{' );
		_say( $st, '    my $chunk = do {' );
		_say( $st, "        my \$out = '';" );
		_emit_range( $st, $stack, $body_from, $body_to );
		_say( $st, '        $out;' );
		_say( $st, '    };' );
		my $args = @fargs ? ', ' . join( ', ', map { _q($_) } @fargs ) : '';
		_say( $st, '    $out .= Compost::Template::_gen_format( $self, '
		 . _q($db) . ', $chunk, ' . _q($format) . "$args );" );
		_say( $st, '}' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_STATE ) {
		my $key = $ins->[4];
		my $val = $ins->[5];
		$val = "$val" if ref $val;
		_line( $st, $ins );
		_say( $st, 'if ( Compost::Template::_gen_state_match( $self, '
		 . _q($key) . ', ' . _q($val) . ' ) ) {' );
		_emit_range( $st, $stack, $body_from, $body_to );
		_say( $st, '}' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_DICE ) {
		my $expr = $ins->[4];
		_line( $st, $ins );
		_say( $st, "\$out .= Compost::Template::_gen_dice( " . _q($expr) . ' );' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_BLOCK ) {
		my $name = $ins->[4];
		_line( $st, $ins );
		_say( $st, 'if ( my $_cb = $BLOCKS{' . _q($name) . '} ) {' );
		_say( $st, '    local $SUPER_BODY = $PARENT_BLOCKS{' . _q($name) . '};' );
		_say( $st, '    $out .= $_cb->( $self, $pa, [] );' );
		_say( $st, '}' );
		_say( $st, 'else {' );
		_emit_range( $st, $stack, $body_from, $body_to );
		_say( $st, '}' );
		return $end + 1;
	}

	die "CodeGen: unhandled block type $blocktype at $pos";
}

# -------------------------
# if / unless / elsif / else / when chains
sub _emit_if_chain {
	my ( $st, $stack, $pos, $to ) = @_;

	my $first   = $stack->[$pos];
	my $is_unless = ( $first->[3] == BLOCK_NOTIF );
	my $end     = _match_end( $stack, $pos, $to );
	# ENDBLOCK of the first arm jumps past the whole chain
	my $chain_end = $stack->[$end][2];
	$chain_end = $end + 1
	 if not defined $chain_end or $chain_end =~ /\D/ or $chain_end < $end + 1;

	my @arms;     # [ test_payload, body_from, body_to ]
	my $else_body;  # [ body_from, body_to ]
	my $cur = $pos;

	while ( 1 ) {
		my $arm_ins = $stack->[$cur];
		my $arm_end = _match_end( $stack, $cur, $to );
		my @test    = @{ $arm_ins }[ 4 .. $#$arm_ins ];
		push @arms, [ \@test, $cur + 1, $arm_end ];

		my $next = $arm_end + 1;
		last if $next >= $chain_end or $next > $#$stack;

		my $next_ins = $stack->[$next];
		if ( $next_ins->[1] == OP_STARTBLOCK and $next_ins->[3] == BLOCK_IF ) {
			$cur = $next;   # elsif
			next;
		}
		if ( $next_ins->[1] == OP_STARTBLOCK and $next_ins->[3] == BLOCK_ELSE ) {
			my $else_end = _match_end( $stack, $next, $to );
			$else_body = [ $next + 1, $else_end ];
		}
		last;
	}

	my $code = $st->{code};
	my $first_test = $arms[0][0];

	if ( $is_unless ) {
		# unless + optional else - no elsif support
		_line( $st, $first );
		_say( $st, 'if ( ! Compost::Template::_gen_test( $self, $pa, $scope_stack, '
		 . _q( $first->[0] ) . ', ' . _test_payload( $first_test ) . ' ) ) {' );
		_emit_range( $st, $stack, $arms[0][1], $arms[0][2] );
		if ( $else_body ) {
			_say( $st, '}' );
			_say( $st, 'else {' );
			_emit_range( $st, $stack, $else_body->[0], $else_body->[1] );
		}
		_say( $st, '}' );
		return ( $else_body ? $else_body->[1] : $arms[0][2] ) + 1;
	}

	# if / elsif / else
	_line( $st, $first );
	for my $i ( 0 .. $#arms ) {
		my ( $test, $from, $arm_to ) = @{ $arms[$i] };
		my $kw = $i == 0 ? 'if' : 'elsif';
		my $db = $i == 0 ? $first->[0] : $stack->[ _find_arm_start( $stack, \@arms, $i, $pos ) ][0];
		_say( $st, '}' ) if $i > 0;
		_say( $st, "$kw ( Compost::Template::_gen_test( \$self, \$pa, \$scope_stack, "
		 . _q($db) . ', ' . _test_payload( $test ) . ' ) ) {' );
		_emit_range( $st, $stack, $from, $arm_to );
	}
	if ( $else_body ) {
		_say( $st, '}' );
		_say( $st, 'else {' );
		_emit_range( $st, $stack, $else_body->[0], $else_body->[1] );
	}
	_say( $st, '}' );

	my $after = $else_body ? $else_body->[1] : $arms[-1][2];
	return $after + 1;
}

# find the STARTBLOCK index of arm $i (for its debug line)
sub _find_arm_start {
	my ( $stack, $arms, $i, $chain_start ) = @_;

	return $chain_start if $i == 0;
	# arms[i][1]-1 is the arm's body start = STARTBLOCK index + 1
	return $arms->[$i][1] - 1;
}

# -------------------------
# matching ENDBLOCK for STARTBLOCK at $start (depth scan)
sub _match_end {
	my ( $stack, $start, $to ) = @_;

	my $depth = 0;
	$to = $#$stack unless defined $to;
	for my $i ( $start .. $to ) {
		my $op = $stack->[$i][1];
		$depth++ if $op == OP_STARTBLOCK;
		if ( $op == OP_ENDBLOCK ) {
			$depth--;
			return $i if $depth == 0;
		}
	}
	die "CodeGen: unclosed block at index $start";
}

# -------------------------
# list/map/random name + global flag from a STARTBLOCK payload
sub _list_name {
	my ( $ins ) = @_;

	my $name   = $ins->[4];
	my $global = ( defined $ins->[5] and $ins->[5] == GLOBAL_VAR ) ? 1 : 0;
	return ( $name, $global );
}

# ====================================================
# Phase 3 fast paths

# -------------------------
# BLOCK_LOOP with (a) scalar-$_ body, (c) magic lexicals, (d) no HASH copy
sub _emit_loop {
	my ( $st, $stack, $ins, $end, $body_from, $body_to ) = @_;

	my ( $name, $global ) = _list_name( $ins );
	my $db   = $ins->[0];
	my $body = _scan_body( $stack, $body_from, $body_to );

	_line( $st, $ins );
	_say( $st, '{' );
	_say( $st, '    my $list = Compost::Template::_gen_loop_list( $self, $pa, $scope_stack, '
	 . _q($db) . ', ' . _q($name) . ", $global );" );

	my $save_magic = $st->{magic_lex};
	my $save_anon  = $st->{anon_lex};

	if ( $body->{simple_anon} ) {
		# (a) body is only literals + simple $_ - no wrapper at all
		$st->{magic_lex} = 0;
		$st->{anon_lex}  = 1;
		_say( $st, '    for my $raw ( @$list ) {' );
		_say( $st, "        my \$__anon__ = ref \$raw eq 'SCALAR' ? \$\$raw : \$raw;" );
		if ( $body_from < $body_to ) {
			$st->{indent} += 2;
			_emit_range( $st, $stack, $body_from, $body_to );
			$st->{indent} -= 2;
		}
		_say( $st, '    }' );
		_say( $st, '}' );
		$st->{magic_lex} = $save_magic;
		$st->{anon_lex}  = $save_anon;
		return $end + 1;
	}

	my $need_wrap = ( $body->{anon} or $body->{magic} );

	_say( $st, '    my $total = scalar @$list;' );
	_say( $st, '    my $count = 0;' );
	_say( $st, '    for my $raw ( @$list ) {' );

	if ( $need_wrap ) {
		_say( $st, '        my $item = Compost::Template::_wrap_anon_item( $raw );' );
		_say( $st, '        Compost::Template::_set_loop_vars( $item, $count, $total );' );
	}
	else {
		# (d) HASH items used as $pa in place - no flatten-copy
		_say( $st, "        my \$item = ref \$raw eq 'HASH' ? \$raw : Compost::Template::_wrap_anon_item( \$raw );" );
	}

	if ( $body->{magic} ) {
		# (c) magic vars as loop lexicals (also on the wrapper via _set_loop_vars)
		_say( $st, '        my $__count__  = $count + 1;' );
		_say( $st, '        my $__index__  = $count;' );
		_say( $st, '        my $__total__  = $total;' );
		_say( $st, '        my $__first__  = $count == 0 ? 1 : 0;' );
		_say( $st, '        my $__last__   = $count == $total - 1 ? 1 : 0;' );
		_say( $st, '        my $__inner__  = $count != 0 && $count != $total - 1 ? 1 : 0;' );
		_say( $st, '        my $__outer__  = !$__inner__;' );
		_say( $st, '        my $__even__   = $count % 2 ? 1 : 0;' );
		_say( $st, '        my $__odd__    = !$__even__;' );
	}

	_say( $st, '        my $loop_pa = $item;' );
	_say( $st, '        my $loop_ss = [ @$scope_stack, $pa ];' );
	_say( $st, '        {' );
	_say( $st, '            my $pa = $loop_pa;' );
	_say( $st, '            my $scope_stack = $loop_ss;' );

	$st->{magic_lex} = $body->{magic} ? 1 : 0;
	$st->{anon_lex}  = 0;
	$st->{indent} += 3;
	_emit_range( $st, $stack, $body_from, $body_to );
	$st->{indent} -= 3;

	_say( $st, '        }' );
	_say( $st, '        $count++;' );
	_say( $st, '    }' );
	_say( $st, '}' );

	$st->{magic_lex} = $save_magic;
	$st->{anon_lex}  = $save_anon;
	return $end + 1;
}

# -------------------------
# what the loop body needs from the item wrapper
sub _scan_body {
	my ( $stack, $from, $to ) = @_;

	my %need = ( anon => 0, magic => 0, simple_anon => 1 );

	for my $i ( $from .. $to - 1 ) {
		my $ins = $stack->[$i];
		next unless defined $ins;
		my $op = $ins->[1];

		if ( $op == OP_DATA ) {
			next;
		}

		if ( $op == OP_VAR ) {
			my $name = $ins->[3] // '';
			my $p    = _parse_var_payload( $ins );
			my $simple_anon = ( $name eq '$_' )
			 && !$p->{filters}
			 && !grep { $_ == ESCAPE_HTML or $_ == ESCAPE_URL } @{ $p->{opts} };

			if ( $simple_anon ) {
				$need{anon} = 1;
				$need{simple_anon} = 0
				 if grep { $_ != VAR_SHRUG } @{ $p->{opts} };
				next;
			}

			$need{simple_anon} = 0;
			$need{anon} = 1 if $name eq '$_';
			if ( $name =~ /^\$(\w+)$/ and $IS_MAGIC{$1} ) {
				$need{magic} = 1;
			}
			next;
		}

		$need{simple_anon} = 0;

		# any other payload string may name $_ or a magic var
		for my $field ( @{ $ins } ) {
			next if ref $field or not defined $field;
			$need{anon} = 1 if $field eq '$_';
			if ( $field =~ /^\$(\w+)$/ and $IS_MAGIC{$1} ) {
				$need{magic} = 1;
			}
		}
	}

	return \%need;
}

# -------------------------
# OP_VAR payload -> { name, parts, opts, filters }
sub _parse_var_payload {
	my ( $ins ) = @_;

	my $name       = $ins->[3];
	my $path_count = $ins->[4] // 0;
	my @parts      = $path_count ? @{ $ins }[ 5 .. 4 + $path_count ] : ();

	my @opts;
	my $c         = 5 + $path_count;
	my $max_opt   = SCOPE_PARENT;
	my $filters   = 0;
	while ( $c <= $#$ins and defined $ins->[$c]
	 and $ins->[$c] =~ /^\d+$/ and $ins->[$c] <= $max_opt ) {
		push @opts, $ins->[$c++];
	}
	if ( $c <= $#$ins and defined $ins->[$c] and $ins->[$c] == 256 ) {
		$filters = 1;
	}

	return {
		name    => $name,
		parts   => \@parts,
		opts    => \@opts,
		filters => $filters,
	};
}

# -------------------------
# inline expression for a simple OP_VAR, or undef to use _gen_var
sub _inline_var {
	my ( $st, $ins ) = @_;

	my $name = $ins->[3];
	return undef unless defined $name;

	my $p = _parse_var_payload( $ins );
	return undef if $p->{filters};
	return undef if grep { $_ == ESCAPE_HTML or $_ == ESCAPE_URL } @{ $p->{opts} };

	# scope changes look at other pa / globals - keep the helper
	return undef if grep {
		$_ == SCOPE_GLOBAL or $_ == SCOPE_PARENT or $_ == GLOBAL_VAR
	} @{ $p->{opts} };

	my $shrug = grep { $_ == VAR_SHRUG } @{ $p->{opts} };

	# $_ in a scalar-only loop body
	if ( $name eq '$_' ) {
		return undef unless $st->{anon_lex};
		return _missing_expr( $st, '$__anon__', '$_', $ins->[0], $shrug );
	}

	# loop magic vars
	if ( $name =~ /^\$(\w+)$/ and $IS_MAGIC{$1} ) {
		my $word = $1;
		return undef unless $st->{magic_lex};
		return "\$$word";
	}

	# simple local: $foo (single part, no path)
	return undef unless $name =~ /^\$\w+$/;
	my $key;
	if ( @{ $p->{parts} } == 1 ) {
		$key = $p->{parts}[0];
	}
	elsif ( @{ $p->{parts} } == 0 and $name =~ /^\$(\w+)$/ ) {
		# counter-style payload: name only
		$key = $1;
	}
	else {
		return undef;
	}
	return undef unless defined $key and $key =~ /^\w+$/;
	return undef if $IS_MAGIC{$key} or $NO_INLINE{$key};

	return _missing_expr( $st, "\$pa->{$key}", $name, $ins->[0], $shrug );
}

# defined-check / missing policy as a single expression
sub _missing_expr {
	my ( $st, $expr, $name, $db, $shrug ) = @_;

	return "($expr // '')" if $shrug;
	return "(defined $expr ? $expr : Compost::Template::_gen_missing( \$self, "
	 . _q($name) . ', ' . _q($db) . ' ))';
}

# ====================================================
# source-string helpers

# single-quoted string with \ and ' escaped
sub _q {
	my ( $text ) = @_;
	return "''" unless defined $text;
	$text =~ s/\\/\\\\/g;
	$text =~ s/'/\\'/g;
	return "'$text'";
}

# every payload element is emitted as a string; Perl coerces as needed
sub _payload {
	my ( $ins ) = @_;
	my @parts = @{ $ins }[ 3 .. $#$ins ];
	return join( ', ', map {
		defined $_ ? _q($_) : 'undef'
	} @parts );
}

sub _test_payload {
	my ( $test ) = @_;
	return join( ', ', map {
		defined $_ ? _q($_) : 'undef'
	} @$test );
}

sub _say {
	my ( $st, $line ) = @_;
	push @{ $st->{code} }, ( '    ' x $st->{indent} ) . $line;
}

# a Perl #line directive mapping generated code to the template source.
# Must be column 0 or Perl will not apply it to runtime dies.
sub _line {
	my ( $st, $ins ) = @_;
	return if $st->{noline};
	my $db = $ins->[0] // '[0:0]';
	my $f  = '';
	my $l  = 0;
	if ( $db =~ m/^\[(\d+)\:(\d+)\]$/ ) {
		$l = $2 || 1;   # DATA ops carry [0:0]; first template line is 1
		my $t = $st->{t};
		if ( exists $t->{_INCLUDE_FILES} and defined $t->{_INCLUDE_FILES}[$1] ) {
			$f = $t->{_INCLUDE_FILES}[$1];
		}
		elsif ( defined $t->{CONFIG}{filename} and $t->{CONFIG}{filename} ne '' ) {
			$f = $t->{CONFIG}{filename};
		}
	}
	else {
		$l = 1;
	}
	$f = '(template)' unless length $f;
	$f =~ s/"/'/g;    # directive filename cannot hold quotes
	push @{ $st->{code} }, "#line $l \"$f\"";
}

# -------------------------
# write generated source beside the cache when eval fails.
# Returns the dump path, or undef when there is no cache path.
sub _dump_failed {
	my ( $t, $src ) = @_;

	return undef unless defined $t->{CONFIG}{cache} and length $t->{CONFIG}{cache};

	my $path = $t->{CONFIG}{cache} . '.failed.pl';
	eval {
		open my $fh, '>', $path or die $!;
		print {$fh} $src;
		close $fh;
		1;
	} or do {
		return '(could not write source: ' . ( $@ || 'unknown' ) . ')';
	};
	return $path;
}

# -------------------------
# die text for a failed eval; mention the dump only when we wrote one
sub _fail_message {
	my ( $err, $path ) = @_;

	$err =~ s/\s+\z//;
	if ( defined $path ) {
		return "Compost::Template::CodeGen failed ($err) - source written to $path\n";
	}
	return "Compost::Template::CodeGen failed ($err)\n";
}

1;
