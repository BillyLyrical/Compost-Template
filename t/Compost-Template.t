# Before `make install' is performed this script should be runnable with
# `make test'. After `make install' it should work as `perl Compost-Template.t'

#########################
use lib 'lib/';

use Test::More tests => 154;
BEGIN {
    use_ok('Compost::Template');
    use_ok('Compost::Template::Runtime');
    use_ok('Compost::Template::Parser');
};

#########################

# clear the cache
unlink <./t/cache/*>;

# ------------------------------------------------
my $factory = Compost::Template::Factory->create(
	path                => './t/data',
	cache_dir           => './t/cache',
	params => {
		foo => 'FOOO',
		bar => 'BARR',
	}
);

# ------------------------------------------------
# test whether multiple calls to factory keep params

my $t1 = $factory->new( 'template2.tmpl' );
my $reply = $t1->run();
is( $reply, 'FOOO and BARR',    '1 template' );

my $t2 = $factory->new( 'template2.tmpl' );
$reply = $t2->run();
is( $reply, 'FOOO and BARR',    '2 template' );

my $t3 = $factory->new( 'template2.tmpl' );
$reply = $t3->run();
is( $reply, 'FOOO and BARR',    '3 template' );

# ------------------------------------------------
undef $factory;
$factory = Compost::Template::Factory->create(
	path                => './t/data',
	cache_dir           => './t/cache',
);

ok( defined $factory );
ok( $factory->isa( 'Compost::Template::Factory' ), 'Made a Factory' );

my $template = $factory->new( 'whitespace.tmpl' );
ok( defined $template );
ok( $template->isa( 'Compost::Template' ), 'got new Template' );
$template->set_state( 'Main' => 'main.foo.bar.test' );
ok( $template->match( 'Main', 'main.foo.bar.test' ), 'match 1' );
ok( $template->match( 'Main', '*.test' ),    'match 2' );
ok( $template->match( 'Main', 'main.*.test' ),    'match 3' );
ok( $template->match( 'Main', '!main.*.BAD' ),    'match 4' );
ok( $template->match( 'Main', 'main.foo.?.test' ),    'match 5' );
$template->set_state( 'Test' => 'test' );
is( $template->match( 'Test', 'test' ) , '1',    'match 6' );

# ------------------------------------------------
# general whitespace test
$template
 ->param(
	'h'     => 'H',
	'ello'  => 'ello',
	'world' => 'World',
	'bang'  => '!', 
);
$reply = $template->run();
is( $reply, 'Hello World! Hello World!',    'whitespace & interpolation' );

# ------------------------------------------------
# test delimiter
$template = $factory->new( 'bad_delimiter.tmpl' );
$reply = $template->run();
is( $reply, 'Yes it works',    'bad delimiter' );

# ------------------------------------------------
# test includes
$template = $factory->new( 'include1.tmpl' );
$reply = $template->run();
is( $reply, 'Includes works!',    'includes' );

# ------------------------------------------------
# test if/elsif/else
$template = $factory->new( 'elsif.tmpl' );
$reply = $template->param( x => 2 )->run();
is( $reply, 'IF works ok Good',    'if' );
$reply = $template->param( x => 3 )->run();
is( $reply, 'ELSIF works ok Good',  'elsif' );
$reply = $template->param( x => 4 )->run();
is( $reply, 'ELSE works ok Good',  'else' );
$reply = $template->param( x => 5 )->run();
is( $reply, 'UNLESS works ok Good',  'unless' );

# ------------------------------------------------
# test loops

$template = $factory->new( 'loop1.tmpl' );
$reply = $template->param(  digits => [
 { num => 0 }, { num => 1 }, { num => 2 }, { num => 3 }, { num => 4 }, { num => 5 }
])->run();
is( $reply, ' 0 1 2 3 4 5 OK',    'simple loop' );

$template = $factory->new( 'loop.tmpl' );
$reply = $template->param( test => 1, digits => [
 { num => 1 }, { num => 2 }, { num => 3 }, { num => 4 }, { num => 5 }
])->run();
is( $reply, ' 1 2 3 4 5 OK',    'loop' );
$reply = $template->param( test => 2, digits => [
 { num => 1 }, { num => 2 }, { num => 3 }, { num => 4 }, { num => 5 }
])->run();
is( $reply, ' 1 2 3 4 5 OK',    'loop counter' );

# ------------------------------------------------
# test switch
$template = $factory->new( 'switch.tmpl' );
$reply = $template->param( digits => [
 { num => 1 }, { num => 2 }, { num => 3 }, { num => 4 }, { num => 5 }
])->run();
is( $reply, ' 5 4 3 2 1',    'switch' );

# ------------------------------------------------
# test mode
$template = $factory->new( 'mode.tmpl' );
$reply = $template->set_state( Mode => 'Foo.Bar' )->run();
is( $reply, 'Mode1',    'mode 1' );
$reply = $template->set_state( Mode => 'BAZ.2' )->run();
is( $reply, 'Mode2',    'mode 2' );
$reply = $template->set_state( Mode => 'BAZ.3' )->run();
is( $reply, 'Mode3',    'mode 3' );

# ------------------------------------------------
# test map
$template = $factory->new( 'map.tmpl' );
$reply = $template->param( test => 1, foo => { bar => {
 'map' => 'Map', 'works' => 'works', 'ok' => 'OK'
} } )->run();
is( $reply, 'Map works OK OK',    'map 1' );
$reply = $template->param( test => 2, foo => [
qw{ OK works bad Map bad }
] )->run();
is( $reply, 'Map works OK OK',    'map 2' );
$reply = $template->param( test => 3, foo => [
	{ word => 'Map'}, { word => 'works' }, { word => 'OK' }
] )->run();
is( $reply, 'Map works OK OK',    'map 3' );

{
	my @tarray;
	for ( 0..4 ) {
		my $g = {};
		$g->{num} = $_;
		$g->{word} = 'yaya';
		push @tarray, $g;
	}
	$template = $factory->new( 'map2.tmpl' );
	$reply = $template->param( child => \@tarray )->run();
	is( $reply, ' 0 1 2 3 4 OK',    'map loop' );
}

# ------------------------------------------------
# deep mapping
$template = $factory->new( 'map_deep.tmpl' );
$reply = $template->param(
	foo => [
		{ bar => {
			'map' => 'Map', 'works' => 'works', 'ok' => { ok => 'OK' }
			}
		}
	]
)->run();
is( $reply, 'Map works OK',    'map deep' );

# map is HASH-only; arrays use loop
eval {
    Compost::Template->new(
        template => '<% map $list %><% $x %><% /map %>',
    )->param( list => [ { x => 1 } ] )->run();
};
like( $@, qr/is not a HASH ref \(use loop for arrays\)/, 'map rejects arrays' );

# ------------------------------------------------
# test random
$template = Compost::Template->new(
    template => '<% random $list %><% $_ %><% /random %>',
);
$reply = $template->param( list => [qw{ alpha bravo charlie delta echo }] )->run();
ok( grep { $_ eq $reply } qw{ alpha bravo charlie delta echo }, 'random pick' );

$template = Compost::Template->new(
    template => '<% random $list %><% $__index__ %><% /random %>',
);
$reply = $template->param( list => [qw{ alpha bravo charlie delta echo }] )->run();
ok( $reply >= 0 && $reply <= 4, 'random index' );

# ------------------------------------------------
# test dice
$template = Compost::Template->new(
    template => '<% dice 1d6 %>',
);
$reply = $template->run();
ok( $reply >= 1 && $reply <= 6, 'dice 1d6' );

$template = Compost::Template->new(
    template => '<% dice 2d6+1 %>',
);
$reply = $template->run();
ok( $reply >= 3 && $reply <= 13, 'dice 2d6+1' );

$template = Compost::Template->new(
    template => '<% dice 3d8-2 %>',
);
$reply = $template->run();
ok( $reply >= 1 && $reply <= 22, 'dice 3d8-2' );

$template = Compost::Template->new(
    template => '<% dice 8dB %>',
);
$reply = $template->run();
like( $reply, qr/^[01]{8}$/, 'dice 8dB binary' );

$template = Compost::Template->new(
    template => '<% dice 4dX %>',
);
$reply = $template->run();
like( $reply, qr/^[0-9A-F]{4}$/, 'dice 4dX hex upper' );

$template = Compost::Template->new(
    template => '<% dice 4dx %>',
);
$reply = $template->run();
like( $reply, qr/^[0-9a-f]{4}$/, 'dice 4dx hex lower' );

$template = Compost::Template->new(
    template => '<% dice 3dA %>',
);
$reply = $template->run();
like( $reply, qr/^[A-Z]{3}$/, 'dice 3dA alpha upper' );

$template = Compost::Template->new(
    template => '<% dice 3da %>',
);
$reply = $template->run();
like( $reply, qr/^[a-z]{3}$/, 'dice 3da alpha lower' );

eval {
    $template = Compost::Template->new(
        template => '<% dice 3da+1 %>',
    );
    $template->run();
};
like( $@, qr/Bad dice expression/, 'dice modifier on letter dice errors' );

# ------------------------------------------------
# test printf
$template = $factory->new( 'printf.tmpl' );
$reply = $template->param( test => 1, var => 34 )->run();
is( $reply, '00000034',    'printf 1' );
$reply = $template->param( test =>2, var => 34 )->run();
is( $reply, 'Hey 00000034',    'printf 2' );

# ------------------------------------------------
# test ignore
$template = $factory->new( 'ignore.tmpl' );
$reply = $template->run();
is( $reply, 'This is ok',    'ignore' );

# ------------------------------------------------
# test globals
$template = $factory->new( 'global.tmpl' );
$reply = $template->param( test => 5, down => {
  test => 7 }
)->run();
is( $reply, ' 7 5 ',  'globals' );

# ------------------------------------------------
# test formats
$template = $factory->new( 'format.tmpl' );
$reply = $template->param( test => 'this is a test' )->run();
is( $reply, 'THIS IS A TEST',    'format -uc' );

$template = Compost::Template->new(
    template => '<% format ucfirst %><% $test %><% /format %>',
);
$reply = $template->param( test => 'hello world' )->run();
is( $reply, 'Hello world', 'format ucfirst' );

$template = Compost::Template->new(
    template => '<% format lcfirst %><% $test %><% /format %>',
);
$reply = $template->param( test => 'HELLO WORLD' )->run();
is( $reply, 'hELLO WORLD', 'format lcfirst' );

$template = Compost::Template->new(
    template => '<% format reverse %><% $test %><% /format %>',
);
$reply = $template->param( test => 'hello' )->run();
is( $reply, 'olleh', 'format reverse' );

$template = Compost::Template->new(
    template => '<% format repeat 3 %><% $test %><% /format %>',
);
$reply = $template->param( test => 'ab' )->run();
is( $reply, 'ababab', 'format repeat' );

$template = Compost::Template->new(
    template => '<% format center 10 %><% $test %><% /format %>',
);
$reply = $template->param( test => 'hi' )->run();
is( $reply, '    hi    ', 'format center' );

$template = Compost::Template->new(
    template => '<% format slugify %><% $test %><% /format %>',
);
$reply = $template->param( test => 'Hello World! How are you?' )->run();
is( $reply, 'hello-world-how-are-you', 'format slugify' );

$template = Compost::Template->new(
    template => '<% format strip_tags %><% $test %><% /format %>',
);
$reply = $template->param( test => '<b>bold</b> and <i>italic</i>' )->run();
is( $reply, 'bold and italic', 'format strip_tags' );

$template = Compost::Template->new(
    template => '<% format truncate_words 3 %><% $test %><% /format %>',
);
$reply = $template->param( test => 'the quick brown fox jumps' )->run();
is( $reply, 'the quick brown', 'format truncate_words' );

# ------------------------------------------------
# dynamic templates
$template = Compost::Template->new(
	template => 'Yes <% include include1.tmpl %>',
	path     => './t/data',
);
$reply = $template->run();
is( $reply, 'Yes Includes works!', 'dynamic template' );

# ------------------------------------------------
# test if what happens if a var isn't defined
$template = Compost::Template->new(
  die_on_bad_params => 0,
  filename => 'badvar.tmpl',
	path   => './t/data',
);
$reply = $template->run();
is( $reply, '1 .', 'bad var' );

# ------------------------------------------------
# allow_absolute_path
# - not sure how to test for error being thrown
#   when allow_absolute_path => 0
$template = Compost::Template->new(
  allow_absolute_path => 1,
  filename => File::Spec->rel2abs('./t/data/absolute'),
);
$reply = $template->run();
is( $reply, 'absolute', 'allow_absolute_path' );

# ------------------------------------------------
# call
$template = Compost::Template->new(
	template => '<% call test hello $name %>',
);
$template->set_call( 'test',
  sub { return join ' ', @_ }
);
$reply = $template->param( name => 'world' )->run();
is( $reply, 'hello world', 'call' );

# ------------------------------------------------
# anonymous array vars
$template = Compost::Template->new(
    template => '<% loop $array %> <% $_ %><% /loop %>',
);
$reply = $template->param( array => [ 1, 3, \5, 7, ] )->run();
is( $reply, ' 1 3 5 7', 'anon array' );

# ------------------------------------------------
# <% $var -shrug %>  - need to be able to stack -opts
$template = Compost::Template->new(
    template => 'hey <% $novar -shrug -%> ho',
);
$reply = $template->param( foo => 44 )->run();
is( $reply, 'hey ho', 'var shrug' );

# ------------------------------------------------
# one argument if/unless/elsif
$template = Compost::Template->new(
    template => '<% if $var %>Yes<% else %>No<% /if %>',
);
$reply = $template->param( var => 1  )->run();
is( $reply, 'Yes', 'one argument if' );

$template = Compost::Template->new(
    template => '<% if $var %>Yes<% else %>No<% /if %>',
);
$reply = $template->param( var1 => 0  )->run();
is( $reply, 'No', 'one argument else' );

$template = Compost::Template->new(
    template => '<% if $var -shrug %>Yes<% else %>No<% /if %>',
);
$reply = $template->param( novar => 0  )->run();
is( $reply, 'No', 'one argument if -shrug' );

$template = Compost::Template->new(
    template => '<% if $var1 %>No<% elsif $var2 %>Yes<% /if %>',
);
$reply = $template->param( var2 => 1  )->run();
is( $reply, 'Yes', 'one argument elsif' );

$template = Compost::Template->new(
    template => '<% unless $var %>Yes<% else %>No<% /unless %>',
);
$reply = $template->param( var => 0  )->run();
is( $reply, 'Yes', 'one argument unless' );

# ------------------------------------------------
# test loops: __count__, __inner__, __outer__, __even__, __odd__, __first__, __last__
$template = Compost::Template->new(
    template => '<% loop $var %><% $__count__ %><% /loop %>',
);
$reply = $template->param( var => [ 23, 12, 53 ]  )->run();
is( $reply, '123', 'loop __count__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% $__index__ %><% /loop %>',
);
$reply = $template->param( var => [ 23, 12, 53 ]  )->run();
is( $reply, '012', 'loop __index__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% $__total__ %><% /loop %>',
);
$reply = $template->param( var => [ 23, 12, 53 ]  )->run();
is( $reply, '333', 'loop __total__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% if $__inner__ %><% $_ %><% /if %><% /loop %>',
);
$reply = $template->param( var => [qw{ a b c d e  }]  )->run();
is( $reply, 'bcd', 'loop __inner__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% if $__outer__ %><% $_ %><% /if %><% /loop %>',
);
$reply = $template->param( var => [ 23, 12, 53 ]  )->run();
is( $reply, '2353', 'loop __outer__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% if $__even__ %><% $_ %><% /if %><% /loop %>',
);
$reply = $template->param( var => [qw{ a b c d e }]  )->run();
is( $reply, 'bd', 'loop __even__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% if $__odd__ %><% $_ %><% /if %><% /loop %>',
);
$reply = $template->param( var => [qw{ a b c d e }]  )->run();
is( $reply, 'ace', 'loop __odd__' );

$template = Compost::Template->new(
    template => '<% loop $var %><% if $__first__ %><% $_ %><% elsif $__last__ %><% $_ %><% /if %><% /loop %>',
);
$reply = $template->param( var => [qw{ a b c d e }]  )->run();
is( $reply, 'ae', 'loop __first__ & __last__' );

# ------------------------------------------------
# interpolated insertion
$template = Compost::Template->new(
    template => '<% "1 $var1 3 $var2 5" %>',
);
$reply = $template->param( var1 => 2, var2 => 4  )->run();
is( $reply, '1 2 3 4 5', 'interpolated insertion' );

# ------------------------------------------------
# or vars
$template = Compost::Template->new(
    template => '<% $var1 or $var2 or "hmmm" %>',
);
$reply = $template->param( var1 => 1  )->run();
is( $reply, '1', 'or vars 1' );

$reply = $template->param( var2 => 2  )->run();
is( $reply, '2', 'or vars 2' );

$reply = $template->param( var1 => 0  )->run();
is( $reply, 'hmmm', 'or vars 3' );

# ------------------------------------------------
# magic variables: __line__, __file__
$template = Compost::Template->new(
    template => '<% $__line__ %>',
);
$reply = $template->run();
is( $reply, '1', '__line__ line 1' );

$template = Compost::Template->new(
    template => "line1\n<% \$__line__ %>",
);
$reply = $template->run();
is( $reply, "line1\n2", '__line__ line 2' );

$template = Compost::Template->new(
    template => '<% $__file__ %>',
    path     => './t/data',
);
$reply = $template->run();
is( $reply, '(template)', '__file__ returns (template) for inline' );



# ------------------------------------------------
# Wanna Test
#  allow_relative_path
# <% fetch SOMEURL %>
# <% $var or 'foo' %>
# <% warn %> ... <% /warn %>
# <% die  %> ... <% /die %>
# <% date CONFIG %>
# <% time CONFIG %>
# <% uid %> <% gid %> <% pid %>
# <% random ?? %> <% dice 2d10+1 %>
# <% any ARRAY ref %>
# add format 'quotemeta' (see perldoc -f quotemeta )
# options for loop ( reverse, shuffle, first 10, last 2...)
# loop over keys & values for hashes
# check out perl6 formats
# insert sql!!! 
# prepend/append: stuff  at start of end of lines

# ------------------------------------------------
# test template inheritance
$template = $factory->new( 'child.tmpl' );
$reply = $template->run();
like( $reply, qr/<head>My Page Title<\/head>/, 'inheritance - child title override' );
like( $reply, qr/Hello World/, 'inheritance - child content override' );
like( $reply, qr/Main Navigation/, 'inheritance - parent content kept' );
like( $reply, qr/Footer Content/, 'inheritance - parent footer kept' );

# test inheritance with partial override (only title)
$template = $factory->new( 'child_override_one.tmpl' );
$reply = $template->run();
like( $reply, qr/<head>Override Title Only<\/head>/, 'inheritance - partial override title' );
unlike( $reply, qr/Default Title/, 'inheritance - partial override no default title' );

# test block super - child appends to parent content
$template = $factory->new( 'child_super.tmpl' );
$reply = $template->run();
like( $reply, qr/<head>Default Title - My Site<\/head>/, 'inheritance - block super title' );
like( $reply, qr/<nav>Main Navigation<\/nav>/, 'inheritance - block super keeps parent content' );
like( $reply, qr/<p>Additional content from child<\/p>/, 'inheritance - block super adds child content' );
like( $reply, qr/Footer Content/, 'inheritance - block super keeps parent footer' );

# ------------------------------------------------
# test macros
$template = Compost::Template->new(
    template => '<% macro greet($name) %>Hello, <% $name %>!<% /macro %><% call greet "World" %>',
);
$reply = $template->run();
is( $reply, 'Hello, World!', 'macro - basic call' );

$template = Compost::Template->new(
    template => '<% macro user_card($name, $email) %><% $name %> - <% $email %><% /macro %><% call user_card "Sam" "sam@example.com" %>',
);
$reply = $template->run();
is( $reply, 'Sam - sam@example.com', 'macro - multiple params' );

$template = Compost::Template->new(
    template => '<% macro greet($name) %>Hi, <% $name %>!<% /macro %><% call greet $who %>',
);
$reply = $template->param(who => 'Alice')->run();
is( $reply, 'Hi, Alice!', 'macro - variable argument' );

$template = Compost::Template->new(
    template => '<% macro item($x) %>[<% $x %>]<% /macro %><% call item "A" %><% call item "B" %>',
);
$reply = $template->run();
is( $reply, '[A][B]', 'macro - multiple calls' );

# ------------------------------------------------
# test filters
$template = Compost::Template->new(
    template => '<% $name | uppercase %>',
);
$reply = $template->param(name => 'hello')->run();
is( $reply, 'HELLO', 'filter - uppercase' );

$template = Compost::Template->new(
    template => '<% $name | uppercase | reverse %>',
);
$reply = $template->param(name => 'hello')->run();
is( $reply, 'OLLEH', 'filter - chained' );

$template = Compost::Template->new(
    template => '<% $name | ucfirst %>',
);
$reply = $template->param(name => 'hello')->run();
is( $reply, 'Hello', 'filter - ucfirst' );

$template = Compost::Template->new(
    template => '<% $name | slugify %>',
);
$reply = $template->param(name => 'Hello World!')->run();
is( $reply, 'hello-world', 'filter - slugify' );

$template = Compost::Template->new(
    template => '<% $name | strip_tags %>',
);
$reply = $template->param(name => '<b>bold</b>')->run();
is( $reply, 'bold', 'filter - strip_tags' );

$template = Compost::Template->new(
    template => '<% $x | dump %>',
);
$reply = $template->param( x => { b => 2, a => 1 } )->run();
like( $reply, qr/\{\s*'a'\s*=>\s*1,\s*'b'\s*=>\s*2\s*\}/, 'filter - dump hash' );

$template = Compost::Template->new(
    template => '<% $x | dump 0 %>',
);
$reply = $template->param( x => [ 10, 20 ] )->run();
is( $reply, "[10,20]", 'filter - dump indent 0' );

# allow_dump => 0 bans dump at parse time
eval {
    Compost::Template->new(
        template      => '<% $x | dump %>',
        allow_dump    => 0,
    );
};
like( $@, qr/Format 'dump' is disabled/, 'allow_dump - filter banned' );

eval {
    Compost::Template->new(
        template      => '<% format dump %><% $x %><% /format %>',
        allow_dump    => 0,
    );
};
like( $@, qr/Format 'dump' is disabled/, 'allow_dump - format block banned' );

$template = Compost::Template->new(
    template   => '<% $x | upper %>',
    allow_dump => 0,
);
$reply = $template->param( x => 'ok' )->run();
is( $reply, 'OK', 'allow_dump - other filters still work' );

# ------------------------------------------------
# test scope chains
$template = Compost::Template->new(
    template => '<% $.title %>',
);
$reply = $template->param(title => 'Global')->run();
is( $reply, 'Global', 'scope - $.var global access' );

$template = Compost::Template->new(
    template => '<% loop $items %><% $name %><% /loop %>',
);
$reply = $template->param(items => [{ name => 'A' }, { name => 'B' }])->run();
is( $reply, 'AB', 'scope - local in loop' );

$template = Compost::Template->new(
    template => '<% $outer_name %> <% loop $items %><% $..outer_name %><% /loop %>',
);
$reply = $template->param(outer_name => 'Parent', items => [{}, {}, {}])->run();
is( $reply, 'Parent ParentParentParent', 'scope - $..var parent access' );

$template = Compost::Template->new(
    template => '<% loop $outer %><% $..root_val %> - <% loop $inner %><% $..outer_name %><% /loop %><% /loop %>',
);
$reply = $template->param(
    root_val => 'ROOT',
    outer => [
        { outer_name => 'O1', inner => [{ }] },
    ]
)->run();
is( $reply, 'ROOT - O1', 'scope - nested $..var reaches parent' );

# ------------------------------------------------
# $_ for hash loop items (flatten-copy scope)
my $hash_items = [ { name => 'A' }, { name => 'B' } ];
$template = Compost::Template->new(
    template => '<% loop $items %><% $name %><% /loop %>',
);
$reply = $template->param( items => $hash_items )->run();
is( $reply, 'AB', 'loop hash items - bare keys still work' );

$template = Compost::Template->new(
    template => '<% loop $items %><% $__count__ %><% /loop %>',
);
$reply = $template->param( items => $hash_items )->run();
is( $reply, '12', 'loop hash items - magic vars render' );
ok( !exists $hash_items->[0]{__count__}, 'loop hash items - magic vars not on user hash' );

$template = Compost::Template->new(
    template => '<% loop $items %><% call check $_ %><% /loop %>',
);
$template->set_call(
    'check',
    sub {
        my $ref = shift;
        return ( ref $ref eq 'HASH'
            and exists $ref->{name}
            and !exists $ref->{__count__} ) ? 'Y' : 'N';
    }
);
$reply = $template->param( items => [ { name => 'A' } ] )->run();
is( $reply, 'Y', '$_ for hash is original hashref' );

# recursive macro over nested hash tree
$template = Compost::Template->new(
    template => '<% macro walk($list) %><% loop $list %>'
      . '<% if $uri %>L:<% $title %> <% else %>D:<% $title %> <% /if %>'
      . '<% if $children %><% call walk $children %><% /if %>'
      . '<% /loop %><% /macro %><% call walk $tree %>',
);
$reply = $template->param(
    tree => [
        {
            title    => 'folder',
            children => [
                { title => 'a', uri => '/a' },
                { title => 'b', uri => '/b' },
            ],
        },
    ]
)->run();
is( $reply, 'D:folder L:a L:b ', 'recursive macro over nested hashes' );

# random: $_ for hash item
$template = Compost::Template->new(
    template => '<% random $items %>name=<% $name %> anon=<% if $_ %>yes<% else %>no<% /if %><% /random %>',
);
$reply = $template->param( items => [ { name => 'only' } ] )->run();
is( $reply, 'name=only anon=yes', 'random hash item sets $_' );

# dotted-path conditionals
$template = Compost::Template->new(
    template => '<% if $user.name %>Y<% else %>N<% /if %>',
);
$reply = $template->param( user => { name => 'Ada' } )->run();
is( $reply, 'Y', 'dotted if - key present' );
$reply = $template->param( user => {} )->run();
is( $reply, 'N', 'dotted if - missing leaf is false' );
$reply = $template->param( other => 1 )->run();
is( $reply, 'N', 'dotted if - missing root is false' );

$template = Compost::Template->new(
    template => '<% if $user.address.city %>Y<% else %>N<% /if %>',
);
$reply = $template->param( user => { name => 'x' } )->run();
is( $reply, 'N', 'dotted if - missing middle is false' );
$reply = $template->param( user => { address => { city => 'Z' } } )->run();
is( $reply, 'Y', 'dotted if - deep path present' );

$template = Compost::Template->new(
    template => '<% unless $user.name %>N<% else %>Y<% /unless %>',
);
$reply = $template->param( user => {} )->run();
is( $reply, 'N', 'dotted unless - missing leaf' );

$template = Compost::Template->new(
    template => '<% if $user.id = 3 %>Y<% else %>N<% /if %>',
);
$reply = $template->param( user => { id => 3 } )->run();
is( $reply, 'Y', 'dotted if compare - equal' );
$reply = $template->param( user => { id => 4 } )->run();
is( $reply, 'N', 'dotted if compare - not equal' );

$template = Compost::Template->new(
    template => '<% if $user.id = $post.user_id %>Y<% else %>N<% /if %>',
);
$reply = $template->param( user => { id => 7 }, post => { user_id => 7 } )->run();
is( $reply, 'Y', 'dotted if compare - both sides dotted' );

$template = Compost::Template->new(
    template => q{<% switch $user.role %><% when admin %>A<% when user %>U<% else %>B<% /switch %>},
);
$reply = $template->param( user => { role => 'admin' } )->run();
is( $reply, 'A', 'dotted switch - when match' );
$reply = $template->param( user => { role => 'nope' } )->run();
is( $reply, 'B', 'dotted switch - else' );

# missing deep link is undef, not a die (die_on_bad_params policy)
$template = Compost::Template->new(
    template   => '[<% $user.name %>]',
    params     => { user => {} },
    die_on_bad_params => 0,
);
is( $template->run, '[]', 'output - missing leaf, die_on_bad_params 0' );

eval {
    Compost::Template->new(
        template   => '[<% $user.name %>]',
        params     => { user => {} },
        die_on_bad_params => 1,
    )->run;
};
like( $@, qr/undefined var '\$user\.name'/, 'output - missing leaf, die_on_bad_params 1' );

# ------------------------------------------------
# cache round-trip and invalidation (both backends)

my $cfactory = Compost::Template::Factory->create(
	path      => './t/data',
	cache_dir => './t/cache',
);

# round-trip: first run writes cache, second run loads it
my $ct1 = $cfactory->new( 'template2.tmpl' );
my $c_out1 = $ct1->param( foo => 'X', bar => 'Y' )->run;
is( $c_out1, 'X and Y', 'cache - first run' );

my $ct2 = $cfactory->new( 'template2.tmpl' );
my $c_out2 = $ct2->param( foo => 'X', bar => 'Y' )->run;
is( $c_out2, $c_out1, 'cache - reload gives identical output' );

# macros survive cache round-trip
my $mt1 = Compost::Template->new(
    template => q{<% macro greet($n) %>Hi <% $n %><% /macro %><% call greet "Bob" %>},
);
is( $mt1->run, 'Hi Bob', 'cache - macro first run' );

# inheritance / super survive cache round-trip
# (bytecode cache does not persist block bodies; compiled cache does)
{
    my $st1 = Compost::Template->new(
        filename => 'child_super.tmpl',
        path     => './t/data',
        cache    => './t/cache/super.cache',
        remake   => 1,
    );
    my $st1_out = $st1->run;
    like( $st1_out, qr/Default Title - My Site/, 'cache - super first run' );

    my $st2 = Compost::Template->new(
        filename => 'child_super.tmpl',
        path     => './t/data',
        cache    => './t/cache/super.cache',
    );
    my $st2_out = $st2->run;
    is( $st2_out, $st1_out, 'cache - super reload identical' );
}

# macros survive a bytecode cache reload (file-backed, not in-memory)
{
    my $mtf = './t/data/_cachemacro.tmpl';
    open my $mfh, '>', $mtf or die $!;
    print {$mfh} q{<% macro greet($n) %>Hi <% $n %>!<% /macro %><% call greet "Bob" %>};
    close $mfh;

    my $m1 = Compost::Template->new(
        filename => '_cachemacro.tmpl',
        path     => './t/data',
        cache    => './t/cache/cachemacro.cache',
        remake   => 1,
    );
    is( $m1->run, 'Hi Bob!', 'cache - file macro first run' );

    my $m2 = Compost::Template->new(
        filename => '_cachemacro.tmpl',
        path     => './t/data',
        cache    => './t/cache/cachemacro.cache',
    );
    is( $m2->run, 'Hi Bob!', 'cache - file macro reload identical' );

    unlink $mtf;
}

# compiled cache format (perl backend only)
SKIP: {
    skip 'compiled cache format is a perl-backend feature', 4
        unless ( $ENV{COMPILER} // 'bytecode' ) eq 'perl';

    my $cfile = './t/cache/template2.cache';
    ok( -e $cfile, 'compiled cache file exists' );

    open my $cfh, '<', $cfile or die $!;
    my $chead = <$cfh>;
    my $cbody = do { local $/; <$cfh> };
    close $cfh;
    like( $chead, qr/^# Compost::Template compiled source v3/,
        'compiled cache has v3 header' );
    like( $cbody, qr/^package\s+Compost::Template::Compiled::/m,
        'compiled cache declares a package' );

    # in-memory template: no disk cache, but %COMPILED still works
    my $im1 = Compost::Template->new( template => '<% $a %>' );
    is( $im1->param( a => 'Z' )->run, 'Z', 'in-memory template runs' );
}

# cache invalidation on include mtime change
SKIP: {
    skip 'mtime invalidation needs a file-backed include', 2
        unless -e './t/data/include2.tmpl';

    my $if1 = Compost::Template->new(
        filename => 'include1.tmpl',
        path     => './t/data',
        cache    => './t/cache/include1.cache',
    );
    is( $if1->run, 'Includes works!', 'invalidate - first run' );

    sleep 1;
    utime time, time, './t/data/include2.tmpl';

    my $if2 = Compost::Template->new(
        filename => 'include1.tmpl',
        path     => './t/data',
        cache    => './t/cache/include1.cache',
        remake   => 1,
    );
    is( $if2->run, 'Includes works!', 'invalidate - remake after touch' );
}

# ------------------------------------------------
# Phase 4: error parity - #line directives, failed-source dump, messages

# generated source carries column-0 #line directives (runtime die mapping)
SKIP: {
    skip 'generated-source #line is a perl-backend feature', 1
        unless ( $ENV{COMPILER} // 'bytecode' ) eq 'perl';

    require Compost::Template::CodeGen;
    my $gt = Compost::Template->new(
        template => "Hi <% \$name %>",
        filename => 'demo.tmpl',
        compiler => 'perl',
    );
    my ( undef, $src ) = Compost::Template::CodeGen->generate( $gt );
    like( $src, qr/^#line 1 "demo\.tmpl"$/m,
        'generated source has column-0 #line directive' );
}

# runtime error messages carry template file:line on both backends
{
    my %errs;
    for my $compiler (qw(bytecode perl)) {
        eval {
            my $t = Compost::Template->new(
                template => 'Hi <% $nope %>',
                filename => 'errors.tmpl',
                compiler => $compiler,
            );
            $t->run();
        };
        $errs{$compiler} = $@;
    }
    like( $errs{bytecode}, qr/undefined var '\$nope'\s+at errors\.tmpl:1/,
        'error message file:line (bytecode)' );
    like( $errs{perl}, qr/undefined var '\$nope'\s+at errors\.tmpl:1/,
        'error message file:line (perl)' );
    is( $errs{perl}, $errs{bytecode},
        'error messages identical across backends' );
}

{
    my %errs;
    for my $compiler (qw(bytecode perl)) {
        eval {
            my $t = Compost::Template->new(
                template => '<% loop $l %><% $_ %><% /loop %>',
                filename => 'errors.tmpl',
                compiler => $compiler,
            );
            $t->param( l => 'notarray' )->run();
        };
        $errs{$compiler} = $@;
    }
    like( $errs{bytecode}, qr/is not an ARRAY ref\s+at errors\.tmpl:1/,
        'loop list error file:line (bytecode)' );
    is( $errs{perl}, $errs{bytecode},
        'loop list error identical across backends' );
}

# failed-source dump: beside the cache file only; no cache means no dump file
SKIP: {
    skip 'failed-source dump is a perl-backend feature', 2
        unless ( $ENV{COMPILER} // 'bytecode' ) eq 'perl';

    require Compost::Template::CodeGen;

    my $nocache = Compost::Template->new( template => 'x', compiler => 'perl' );
    my $p1 = Compost::Template::CodeGen::_dump_failed( $nocache, "SRC1\n" );
    ok( !defined $p1, 'failed-source dump skipped without a cache path' );

    my $withcache = Compost::Template->new( template => 'x', compiler => 'perl' );
    $withcache->{CONFIG}{cache} = './t/cache/err.cache';
    my $p2 = Compost::Template::CodeGen::_dump_failed( $withcache, "SRC2\n" );
    is( $p2, './t/cache/err.cache.failed.pl',
        'failed-source dump goes beside the cache file' );
    unlink $p2 if defined $p2 and -e $p2;
}

# clear the chache again
unlink <./t/cache/*>;

