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
# On failure the source is dumped next to the cache (or tmpdir) for debugging.
sub compile {
	my ( $class, $t ) = @_;

	my ( $pkg, $src ) = $class->generate( $t );
	my $ok = eval $src;
	if ( $@ or not $ok ) {
		my $err = $@ || 'generated source did not return true';
		my $path = _dump_failed( $t, $src );
		die "Compost::Template::CodeGen failed ($err) - source written to $path\n";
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
sub _emit_range {
	my ( $st, $stack, $from, $to ) = @_;

	my $pos = $from;
	while ( $pos < $to ) {
		my $ins = $stack->[$pos];
		unless ( defined $ins ) {
			die "CodeGen: missing instruction at $pos";
		}
		my $op = $ins->[1];

		if ( $op == OP_DATA ) {
			my $text = $ins->[3];
			_line( $st, $ins );
			if ( defined $text and length $text ) {
				_say( $st, "\$out .= " . _q( $text ) . ";" );
			}
			$pos++;
		}
		elsif ( $op == OP_VAR ) {
			_line( $st, $ins );
			_say( $st, "\$out .= Compost::Template::_gen_var( \$self, \$pa, \$scope_stack, "
			 . _q( $ins->[0] ) . ', ' . _payload( $ins ) . ' );' );
			$pos++;
		}
		elsif ( $op == OP_PRINTF ) {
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
		my ( $name, $global ) = _list_name( $ins );
		_line( $st, $ins );
		_say( $st, '{' );
		_say( $st, '    my $list = Compost::Template::_gen_loop_list( $self, $pa, $scope_stack, '
		 . _q($db) . ', ' . _q($name) . ", $global );" );
		_say( $st, '    my $total = scalar @$list;' );
		_say( $st, '    my $count = 0;' );
		_say( $st, '    for my $raw ( @$list ) {' );
		_say( $st, '        my $item = Compost::Template::_wrap_anon_item( $raw );' );
		_say( $st, '        Compost::Template::_set_loop_vars( $item, $count, $total );' );
		_say( $st, '        my $loop_pa = $item;' );
		_say( $st, '        my $loop_ss = [ @$scope_stack, $pa ];' );
		_say( $st, '        {' );
		_say( $st, '            my $pa = $loop_pa;' );
		_say( $st, '            my $scope_stack = $loop_ss;' );
		_emit_range( $st, $stack, $body_from, $body_to );
		_say( $st, '        }' );
		_say( $st, '        $count++;' );
		_say( $st, '    }' );
		_say( $st, '}' );
		return $end + 1;
	}

	if ( $blocktype == BLOCK_RANDOM ) {
		my ( $name, $global ) = _list_name( $ins );
		_line( $st, $ins );
		_say( $st, '{' );
		_say( $st, '    my $item = Compost::Template::_gen_random_item( $self, $pa, $scope_stack, '
		 . _q($db) . ', ' . _q($name) . ", $global );" );
		_say( $st, '    my $pa = $item;' );
		_say( $st, '    my $scope_stack = [];' );
		_emit_range( $st, $stack, $body_from, $body_to );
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
		_emit_range( $st, $stack, $body_from, $body_to );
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

# a plain comment showing the template source line
sub _line {
	my ( $st, $ins ) = @_;
	return if $st->{noline};
	my $db = $ins->[0] // '[0:0]';
	my $f  = '';
	my $l  = 0;
	if ( $db =~ m/^\[(\d+)\:(\d+)\]$/ ) {
		$l = $2;
		my $t = $st->{t};
		if ( exists $t->{_INCLUDE_FILES} and defined $t->{_INCLUDE_FILES}[$1] ) {
			$f = $t->{_INCLUDE_FILES}[$1];
		}
		elsif ( defined $t->{CONFIG}{filename} and $t->{CONFIG}{filename} ne '' ) {
			$f = $t->{CONFIG}{filename};
		}
	}
	$f = '(template)' unless length $f;
	_say( $st, "# line $l \"$f\"" );
}

# -------------------------
sub _dump_failed {
	my ( $t, $src ) = @_;

	my $path;
	eval {
		if ( defined $t->{CONFIG}{cache} and length $t->{CONFIG}{cache} ) {
			$path = $t->{CONFIG}{cache} . '.failed.pl';
		}
		else {
			require File::Spec;
			$path = File::Spec->catfile( File::Spec->tmpdir,
				'compost-codegen-failed-' . $$ . '.pl' );
		}
		open my $fh, '>', $path or die $!;
		print {$fh} $src;
		close $fh;
		1;
	} or do {
		$path = '(could not write source: ' . ( $@ || 'unknown' ) . ')';
	};
	return $path;
}

1;
