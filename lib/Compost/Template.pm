package Compost::Template;

# See Compost::Template.pod for documentation

use strict;
use warnings;
use 5.014;
use autodie;

use Path::Tiny;
use Compost::Template::Misc;
use Compost::Template::Constants qw(:all);

our $VERSION = '0.6.1';

use constant {
	DELIMITER => "\0\n",
};

# Compiled regexes
my $RE_CACHE_KEY  = qr/^(\w+)\.\w+$/;
my $RE_INCLUDE_GUARD = qr/^#/;
my $RE_COMPILED_HEADER = qr/^# Compost::Template compiled source v3$/;

# process-wide compiled-template cache: key -> { coderef, pkg, meta, cache }
my %COMPILED;


# -------------------
sub new {
	my ( $class, %opt ) = @_;

	my $compiler = $opt{compiler} // $ENV{COMPILER} // 'bytecode';
	die "Invalid compiler '$compiler' (expected 'perl' or 'bytecode')"
	 unless ( $compiler eq 'perl' or $compiler eq 'bytecode' );

	my $self = bless( { CONFIG => {
		filename            => '',
		max_depth           => 10,
		die_on_bad_params   => 1,
		remake              => 0,
		allow_absolute_path => 0,
		allow_relative_path => 1,
		no_includes         => 0,
		allow_dump          => 1,
		compiler            => $compiler,
	} }, ref $class || $class );
	map { $self->{CONFIG}{$_} = $opt{$_} } keys %opt;
	$self->{CONFIG}{compiler} = $compiler;

	# pull in the factory's params
	if ( defined $opt{params} ) {
		$self->param( $opt{params} );
	}

	# set up the template paths
	$self->{CONFIG}{path} = [];

	if ( exists $ENV{COMPOST_TEMPLATE_ROOT} and defined $ENV{COMPOST_TEMPLATE_ROOT} ) {
		push @{ $self->{CONFIG}{path} }, path( $ENV{COMPOST_TEMPLATE_ROOT} )->absolute->stringify;
	}

	if ( exists $opt{path} and defined $opt{path} ) {
		push @{ $self->{CONFIG}{path} },
		 map { s{/*$}{/}; path( $_ )->absolute->stringify }
		 ( ref $opt{path} eq 'ARRAY' ) ? @{ $opt{path} } : $opt{path};
	}

	unless ( scalar @{ $self->{CONFIG}{path} } ) {
		push @{ $self->{CONFIG}{path} }, path( '.' )->absolute->stringify;
	}

	# define cache location
	if ( exists $opt{cache} ) {
		$self->{CONFIG}{cache} = path( $opt{cache} )->absolute->stringify;
	}
	elsif ( exists $opt{cache_dir} ) {
		my $basename = ( defined $opt{filename} and $opt{filename} =~ $RE_CACHE_KEY ) ? $1 : 'template';
		$self->{CONFIG}{cache} = path( $opt{cache_dir}, "$basename.cache" )->absolute->stringify;
	}

	# use cache?
	if ( not defined $opt{template}
	 and defined $self->{CONFIG}{cache}
	 and $self->{CONFIG}{remake} == 0
	 and -e $self->{CONFIG}{cache}
	 and -s _ and -r _  ) {

		# compiled .pm cache (compiler => 'perl')
		if ( $compiler eq 'perl' and _is_compiled_cache( $self->{CONFIG}{cache} ) ) {
			my $key   = _compiled_key( $self );
			my $entry = $COMPILED{$key};

			if ( not $entry ) {
				my $pkg = _load_compiled_file( $self->{CONFIG}{cache} );
				if ( defined $pkg ) {
					my ( $run, $meta );
					{
						no strict 'refs';
						$run  = \&{"${pkg}::run"};
						$meta = \%{"${pkg}::META"};
					}
					$entry = {
						coderef => $run,
						pkg     => $pkg,
						meta    => $meta,
						cache   => $self->{CONFIG}{cache},
					};
					$COMPILED{$key} = $entry;
				}
			}

			if ( $entry and _compiled_valid( $entry ) ) {
				my $s = bless {
					_PARAMS  => $self->{_PARAMS},
					CONFIG   => $self->{CONFIG},
					_RUN     => $entry->{coderef},
					_PKG     => $entry->{pkg},
				}, ref $self || $self;
				return $s;
			}
		}

		# bytecode cache (any compiler: _compile_perl can use the bytecode too)
		elsif ( _is_bytecode_cache( $self->{CONFIG}{cache} ) ) {
			my $usecache = 1;

			my $s = _read_cache( $self->{CONFIG}{cache});
			$s->{_PARAMS} = $self->{_PARAMS};
			$s->{CONFIG}{compiler} = $self->{CONFIG}{compiler};

			my $mtime = ( stat( $s->{CONFIG}{cache} ) )[9];
			for my $f ( @{ $s->{_INCLUDE_FILES} } ) {
				if ( $f =~ $RE_INCLUDE_GUARD ) {          # previously missing include
					$f =~ s/^#//;
					if ( $s->_find_file( $f ) ) {          # now found - stale
						$usecache = 0;
						last;
					}
					next;
				}
				if ( ( stat( $f ) )[9] > $mtime ) {       # file has changed
					$usecache = 0;
					last;
				}
			}

			# we got a cached parse tree
			if ( $usecache ) {
				$s->_compile_perl if $s->{CONFIG}{compiler} eq 'perl';
				return $s;
			}
		}
		# else: unknown cache format - fall through and reparse
	}

	# parse tokens - reduce template to a list of commands
	require Compost::Template::Parser;
	if ( defined $opt{template} ) {
		delete $self->{CONFIG}{cache};
		$self->{_TEMPLATE_TEXT} = $opt{template};
		my $buf = _add_debug_data( $opt{template}, 0 );
		$self->{_STACK} = $self->_parse( \$buf );
	}
	else {
		$self->{_STACK} = $self->_parse( $self->_include( $self->{CONFIG}{filename} ));
	}

	# empty file cache
	$self->{_FILE_CACHE} = {};

	# cache template
	if ( $self->{CONFIG}{cache} ) {
		if ( $compiler eq 'perl' ) {
			# write compiled .pm cache after _compile_perl (which generates source)
			# handled below
		}
		else {
			$self->_dump();
		}
	}

	$self->_compile_perl
	 if $self->{CONFIG}{compiler} eq 'perl';

	return $self;
}

# -------------------
sub param {
	my $s = shift;

	if ( scalar @_ == 1 ) {
		die "Invalid Parameter, '$_[0]' is not a HASH"
		  unless ( ref $_[0] eq 'HASH' );
		for ( keys %{ $_[0] } ) {
			$s->{_PARAMS}{$_} = ${ $_[0] }{$_};
		}
	}
	else {
		while (@_) {
			my $k = shift;
			last unless (@_);
			$s->{_PARAMS}{$k} = shift;
		}
	}
	return $s;
}

# -------------------
sub run {
	my $s = shift;

	if ( $s->{CONFIG}{compiler} eq 'perl' ) {
		my $output = $s->{_RUN}->( $s, $s->{_PARAMS}, [] );
		$s->{_PARAMS} = {};
		return $output;
	}

	require Compost::Template::Runtime;
	my $output = $s->_process_commands(
		$s->{_STACK}, $s->{_PARAMS}, 0
	);
	$s->{_PARAMS} = {};
	return $output;
}

# -------------------
sub reply {
	my $s = shift;

	$s->param(@_);
	print "Content-type: text/html\n\n";
	print $s->run;
	exit 0;
}

# -------------------
sub set_call {
	my ( $s, $name, $callback ) = @_;

	die "set_call '$name':'$callback' is not a code ref\n"
	 unless ref $callback;
	$s->{_CALLS}{$name} = $callback;
	return $s;
}

# -------------------
sub delete_call {
	my ( $s, $name ) = @_;
	delete $s->{_CALLS}{$name};
	return $s;
}

# -------------------
sub set_state {
	my ( $s, $key, $val ) = @_;
	$s->{CONFIG}{State}{$key} = $val;
	return $s;
}

# -------------------
sub get_state {
	my ( $s, $key ) = @_;
	return '' unless ( exists $s->{CONFIG}{State}{$key} );
	return $s->{CONFIG}{State}{$key};
}

# -------------------
sub match {
	my ( $s, $key, $test ) = @_;

	return 0 unless ( exists $s->{CONFIG}{State}{$key} );
	my $state = $s->{CONFIG}{State}{$key};

	if ( $test !~ m/[\!\*\?]/ ) {
		return ( $test eq $state ) ? 1 : 0;
	}

	my $match  = ( $test =~ s/^!// ) ? 0 : 1;
	my $regex  = _make_match( $test );
	my $ret    = ( $state =~ m/^$regex$/ ) ? 1 : 0;
	my $notRet = ( $ret == 1 ) ? 0 : 1;
	return ( $match ) ? $ret : $notRet;
}

# ==============
# private subs

# -------------------
# peek at cache file format
sub _is_compiled_cache {
	my ( $file ) = @_;
	open my $fh, '<', $file or return 0;
	my $line = <$fh>;
	close $fh;
	return 0 unless defined $line;
	return ( $line =~ $RE_COMPILED_HEADER ) ? 1 : 0;
}

sub _is_bytecode_cache {
	my ( $file ) = @_;
	open my $fh, '<', $file or return 0;
	my $line = <$fh>;
	close $fh;
	return 0 unless defined $line;
	return ( $line =~ /^V,\d+/ ) ? 1 : 0;
}

# -------------------
sub _compile_perl {
	my $s = shift;

	require Compost::Template::Runtime;
	require Compost::Template::CodeGen;

	my $key = _compiled_key( $s );

	# in-memory hit (skip when remake forces a fresh compile)
	if ( defined $key and not $s->{CONFIG}{remake} ) {
		if ( my $entry = $COMPILED{$key} ) {
			if ( _compiled_valid( $entry ) ) {
				$s->{_RUN} = $entry->{coderef};
				return $s;
			}
			delete $COMPILED{$key};
		}
	}

	my ( $pkg, $src ) = Compost::Template::CodeGen->generate( $s );
	my $ok = eval $src;
	if ( $@ or not $ok ) {
		my $err = $@ || 'generated source did not return true';
		my $path = Compost::Template::CodeGen::_dump_failed( $s, $src );
		die "Compost::Template::CodeGen failed ($err) - source written to $path\n";
	}
	{
		no strict 'refs';
		$s->{_RUN} = \&{"${pkg}::run"};
	}

	# write .pm cache
	if ( defined $s->{CONFIG}{cache} and length $s->{CONFIG}{cache} ) {
		_write_compiled_file( $s->{CONFIG}{cache}, $src );
	}

	if ( defined $key ) {
		my $meta;
		{
			no strict 'refs';
			$meta = \%{"${pkg}::META"};
		}
		$COMPILED{$key} = {
			coderef => $s->{_RUN},
			pkg     => $pkg,
			meta    => $meta,
			cache   => $s->{CONFIG}{cache},
		};
	}
	return $s;
}

# -------------------
# cache key: cache path if set, digest of in-memory text, else undef (no cache)
sub _compiled_key {
	my $s = shift;

	if ( defined $s->{CONFIG}{cache} and length $s->{CONFIG}{cache} ) {
		return $s->{CONFIG}{cache};
	}
	if ( defined $s->{_TEMPLATE_TEXT} ) {
		require Digest::MD5;
		return 'mem:' . Digest::MD5::md5_hex( $s->{_TEMPLATE_TEXT} );
	}
	return undef;
}

# -------------------
# an entry is stale when any include is newer than the cache file
# (same rule as the bytecode _read_cache check)
sub _compiled_valid {
	my ( $entry ) = @_;

	# in-memory text cache: key is the source, always valid
	return 1 unless defined $entry->{cache};

	my $mtime = ( stat( $entry->{cache} ) )[9];
	return 0 unless defined $mtime;

	my $includes = $entry->{meta}{includes} || [];
	for my $f ( @$includes ) {
		next if $f =~ $RE_INCLUDE_GUARD;      # previously missing include
		my $im = ( stat( $f ) )[9];
		return 0 if defined $im and $im > $mtime;
	}
	return 1;
}

# -------------------
# load a compiled .pm cache; returns package name or undef
sub _load_compiled_file {
	my ( $file ) = @_;

	my $src = path( $file )->slurp_raw;
	return undef unless $src =~ $RE_COMPILED_HEADER;

	my ( $pkg ) = $src =~ /^package\s+([\w:]+);/m;
	return undef unless defined $pkg;

	my $ok = eval $src;
	return undef if $@ or not $ok;
	return $pkg;
}

# -------------------
sub _write_compiled_file {
	my ( $file, $src ) = @_;

	my $path = Compost::Template::Misc::safe_file( $file );
	path( $path )->spew_raw( $src );
}

# -------------------
sub _read_cache {
	my $file = shift;

	open( my $fh, '<', $file );
	sysread( $fh, my $buffer, -s $file )
	 or die "Unable to sysread '$file':$!";
	close $fh;

	my $self = bless {
		_PARAMS     => {},
		CONFIG      => {},
		CACHE_FILES => [],
	}, 'Compost::Template';

	my @lines = split DELIMITER, $buffer;
	my @stack;
	my $c = 0;

	while ( $c <= $#lines ) {
		my $line = $lines[$c++];
		next if $line eq '';
		my $first = substr( $line, 0, 1 );

		if ( $first eq 'V' ) {  # version header
			my ( undef, $ver ) = split ',', $line;
			die "Cache version mismatch in '$file': expected " . CACHE_VERSION . ", got $ver"
			 unless ( defined $ver and $ver == CACHE_VERSION );
		}
		elsif ( $first eq '0' ) {  # OP_CONFIG = 0
			my ( $op, $key, $val, $val2 ) = split ',', $line;
			if ( $key eq 'cache' ) {
				$self->{CONFIG}{cache} = $val;
			}
			elsif ( $key eq 'filename' ) {
				$self->{CONFIG}{filename} = $val;
			}
			elsif ( $key eq 'includes' ) {
				push @{ $self->{_INCLUDE_FILES} }, $val;
			}
			elsif ( $key eq 'path' ) {
				push @{ $self->{CONFIG}{path} }, $val;
			}
			elsif ( $key eq 'config' ) {
				$self->{CONFIG}{$val} = $val2;
			}
			else {
				die "Unknown CONFIG key '$key' in cache '$file' line $c";
			}
		}
		elsif ( $first eq 'M' ) {  # macro: M,name,nparams,ninstrs,p1,...,pn
			my @f = split ',', $line;
			shift @f;                      # drop 'M'
			my $name    = shift @f;
			my $nparams = shift @f // 0;
			my $ninstrs = shift @f // 0;
			my @params  = splice @f, 0, $nparams;
			my $body    = _read_instrs( \@lines, \$c, $ninstrs, $file );
			$self->{_MACROS}{$name} = { params => \@params, body => $body };
		}
		elsif ( $first eq 'B' ) {  # block body: B,name,ninstrs
			my ( undef, $name, $ninstrs ) = split ',', $line;
			my $body = _read_instrs( \@lines, \$c, $ninstrs // 0, $file );
			$self->{_BLOCK_BODIES}{$name} = $body;
		}
		elsif ( $first eq 'P' ) {  # parent block body: P,name,ninstrs
			my ( undef, $name, $ninstrs ) = split ',', $line;
			my $body = _read_instrs( \@lines, \$c, $ninstrs // 0, $file );
			$self->{_PARENT_BLOCK_BODIES}{$name} = $body;
		}
		elsif ( $first ne '[' ) {
			die "Bad line $c '$line' in cache '$file'";
		}
		else {
			push @stack, _decode_instr( $line );
		}
	}
	$self->{_STACK} = \@stack;

	return $self;
}

# -------------------
# consume $n instruction lines starting at $$cursor
sub _read_instrs {
	my ( $lines, $cursor, $n, $file ) = @_;

	my @body;
	for ( 1 .. $n ) {
		die "Cache '$file' truncated: expected $n instructions"
		 if $$cursor > $#$lines;
		my $line = $lines->[$$cursor++];
		die "Bad instruction '$line' in cache '$file'"
		 unless substr( $line, 0, 1 ) eq '[';
		push @body, _decode_instr( $line );
	}
	return \@body;
}

# -------------------
# one instruction line -> arrayref; OP_DATA payload keeps raw commas
sub _decode_instr {
	my ( $line ) = @_;

	if ( $line =~ s/^(\[\d+:\d+\]),(1),(\d+),// ) {  # OP_DATA = 1
		return [ $1, $2, $3, $line ];
	}
	return [ split( ',', $line ) ];
}

# -------------------
sub _make_match {
	my $test = shift;

	return !warn "Invalid Match '$test'\n" unless (
		   $test =~ m/^\!?[\w\.\*\?]+$/
		&& $test !~ m/[\*\?][\*\?]/
		&& $test !~ m/\.\./
		&& $test !~ m/^\./
		&& $test !~ m/\.$/
	);

	# define regex atoms
	my $one  = '\w+';
	my $any  = "$one(\\.$one)*";

	$test =~ s/\./'\.'/eg;
	$test =~ s/\?/$one/g;
	$test =~ s/\*/$any/g;
	return qr/$test/;
}

# -------------------
sub _find_file {
	my ( $s, $file ) = @_;

	# is it an absolute path
	if ( path( $file )->is_absolute ) {
		if ( $s->{CONFIG}{allow_absolute_path} == 0 ) {
			die "Illegal attempt to read absolute path '$file'";
		}
		my $filename = Compost::Template::Misc::safe_file( $file );
		return ( -r $filename ) ? $filename : undef;
	}

	# is it in path
	for my $path ( @{ $s->{CONFIG}{path} } ) {
		my $filename = path( $path, $file )->stringify;

		$filename = path( $filename )->absolute->stringify
		 if ( $s->{CONFIG}{allow_relative_path} == 1 );

		$filename = Compost::Template::Misc::safe_file( $filename );
		return Compost::Template::Misc::safe_file( $filename )
		 if ( -e $filename and -r _ );
	}

	return undef;
}

# ==============
package Compost::Template::Factory;

# -------------------
# wrapper around instantiation - holds vars
#
# my $factory = Compost::Template::Factory->create( @options );
# my $t = $factory->new( $filename );
#
sub create {
	my $class = shift;
	my $self  = { @_ };
	return bless $self, ref $class || $class;
}

sub new {
	my ( $s, $filename ) = @_;
	return Compost::Template->new( 'filename' => $filename, %{ $s } );
}

1;
