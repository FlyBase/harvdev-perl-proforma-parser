#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use XML::DOM;

# Regression tests for DB-1075 single-valued pub_dbxref guards in FlyBase::Proforma::Pub
# (run inside the parser image: prove -Ilib/perl5 t/pub_single_valued_dbxref.t).

{
    package TestFakeSth;
    sub new { my ($cls, $cb) = @_; bless { cb => $cb, rows => [], err => undef, errstr => undef }, $cls; }
    sub execute {
        my ($self, @binds) = @_;
        my ($ok, $rows, $fetch_err) = $self->{cb}->(@binds);
        if (!$ok) {
            $self->{err}    = 1;
            $self->{errstr} = $fetch_err || 'execute failed';
            return undef;
        }
        $self->{rows}      = $rows;
        $self->{fetch_err} = $fetch_err;
        return 1;
    }
    sub fetchrow_array {
        my $self = shift;
        my $r = shift @{ $self->{rows} };
        if ( !defined $r ) {
            if ( $self->{fetch_err} ) {
                $self->{err}    = 1;
                $self->{errstr} = $self->{fetch_err};
            }
            return ();
        }
        return @$r;
    }
    sub err    { $_[0]->{err} }
    sub errstr { $_[0]->{errstr} }
    sub finish {}
}

{
    package TestFakeDbh;
    sub new { my ($cls, $cb) = @_; bless { cb => $cb, errstr => undef }, $cls; }
    sub errstr { $_[0]->{errstr} }
    sub prepare {
        my ($self, $sql) = @_;
        return TestFakeSth->new( sub { $self->{cb}->( $sql, @_ ) } );
    }
}

use FlyBase::Proforma::Pub;

no warnings 'redefine';
*FlyBase::Proforma::Pub::validate_pub = sub { 1 };
*FlyBase::Proforma::Util::validate_cvterm = sub { 1 };
$FlyBase::Proforma::Util::curator{sm} = 'Steven';

my %db_current = (
    'FBrf0195187:DOI'    => ['10.1126/science.1137931'],
    'FBrf0195187:pubmed' => ['17363675'],
    'FBrf0195187:PMCID'  => ['PMC1234567'],
    'FBrf0200189:DOI'    => [],
    'FBrf0200190:DOI'    => ['10.1111/orig'],
    'FBrf0200191:DOI'    => ['10.1111/clearme'],
    'FBrf0200192:DOI'    => ['10.1111/first'],
    'FBrf0200193:isbn'   => ['0123456789'],
    'FBrf0200194:DOI'    => [],
    'FBrf0200195:DOI'    => ['10.2222/orig'],
);
my %db_all = (
    %db_current,
    'FBrf0200194:DOI' => ['10.9999/historical'],
);

my $inject_exec_fail  = 0;
my $inject_fetch_fail = 0;

my $dbh = TestFakeDbh->new(
    sub {
        my ( $sql, $fbrf, $db ) = @_;
        if ( $sql =~ /pub_dbxref/ ) {
            return ( 0, [], 'simulated execute error' ) if $inject_exec_fail;
            my $table = ( $sql =~ /is_current\s*=\s*'t'/ ) ? \%db_current : \%db_all;
            my $list  = $table->{"$fbrf:$db"} || [];
            return ( 1, [ map { [$_] } @$list ], $inject_fetch_fail ? 'simulated fetch error' : undef );
        }
        return ( 1, [], undef );
    }
);

sub run_mode {
    my ( $mode, %ph ) = @_;
    my $err = '';
    open my $olderr, '>&', \*STDERR or die $!;
    close STDERR;
    open STDERR, '>', \$err or die $!;
    my $pub = FlyBase::Proforma::Pub->new( db => $dbh );
    my ($xml) = eval { $pub->$mode(%ph) };
    my $died = $@;
    close STDERR;
    open STDERR, '>&', $olderr or die $!;
    return ( $xml || '', $err, $died );
}

# 1. Original DB-1075 conflict rejected in both process() and validate() (-v)
{
    my ( $xml, $err, $died ) = run_mode( 'process', P22 => 'FBrf0195187', P11d => '10.4161/fly.4561' );
    is( $died, '', 'process does not die on conflict' );
    like( $err, qr/ERROR: FBrf0195187 already has DOI '10\.1126\/science\.1137931'/, 'process rejects duplicate DOI' );
    unlike( $xml, qr/10\.4161\/fly\.4561/, 'process omits duplicate DOI XML' );

    my ( undef, $verr, $vdied ) = run_mode( 'validate', pub => 'FBrf0195187', P22 => 'FBrf0195187', P11d => '10.4161/fly.4561', cur => 'sm' );
    is( $vdied, '', 'validate does not die on conflict' );
    like( $verr, qr/ERROR: FBrf0195187 already has DOI '10\.1126\/science\.1137931'/, 'validate (-v) rejects duplicate DOI' );
}

# 2. Intra-run validate() parity: unmarked A then unmarked B rejected; !c B then unmarked B accepted
{
    my ( undef, $e1 ) = run_mode( 'validate', pub => 'FBrf0200189', P22 => 'FBrf0200189', P11d => '10.1/A', cur => 'sm' );
    unlike( $e1, qr/ERROR:/, 'validate accepts initial unmarked A' );
    my ( undef, $e2 ) = run_mode( 'validate', pub => 'FBrf0200189', P22 => 'FBrf0200189', P11d => '10.1/B', cur => 'sm' );
    like( $e2, qr/ERROR: FBrf0200189 already has DOI '10\.1\/A'/, 'validate rejects unmarked B after unmarked A' );

    my ( undef, $e3 ) = run_mode( 'validate', pub => 'FBrf0200195', P22 => 'FBrf0200195', P11d => '10.2/B', 'P11d.upd' => 'c', cur => 'sm' );
    unlike( $e3, qr/ERROR:/, 'validate accepts !c orig->B' );
    my ( undef, $e4 ) = run_mode( 'validate', pub => 'FBrf0200195', P22 => 'FBrf0200195', P11d => '10.2/B', cur => 'sm' );
    unlike( $e4, qr/ERROR:/, 'validate accepts unmarked repeat B after !c orig->B' );

    # Malformed P28 must report format error and must NOT be recorded as pending
    my ( undef, $e5 ) = run_mode( 'validate', pub => 'FBrf0200196', P22 => 'FBrf0200196', P28 => '1234567', cur => 'sm' );
    like( $e5, qr/ERROR: PMCID must be 1 entry/, 'validate rejects malformed P28' );
    my ( undef, $e6 ) = run_mode( 'validate', pub => 'FBrf0200196', P22 => 'FBrf0200196', P28 => 'PMC1234567', cur => 'sm' );
    unlike( $e6, qr/ERROR:/, 'validate accepts valid P28 after earlier malformed P28 was rejected' );
}

# 3. Intra-run process(): empty -> A -> !c B deletes A and inserts B with is_current=true
{
    my ( $xml1, $e1 ) = run_mode( 'process', P22 => 'FBrf0200189', P11d => '10.1/A' );
    unlike( $e1, qr/ERROR:/, 'process accepts initial A' );
    like( $xml1, qr/<is_current>true<\/is_current>/, 'single-valued insert sets is_current=true' );

    my ( $xml2, $e2 ) = run_mode( 'process', P22 => 'FBrf0200189', P11d => '10.1/B', 'P11d.upd' => 'c' );
    unlike( $e2, qr/ERROR:/, 'process accepts !c A->B' );
    like( $xml2, qr/<pub_dbxref op="delete">.*10\.1\/A/s, 'process !c deletes in-load A' );
    like( $xml2, qr/<pub_dbxref>.*10\.1\/B.*<is_current>true<\/is_current>/s, 'process !c inserts B as current' );
}

# 4. Intra-run process(): orig -> !c B -> unmarked B succeeds; orig -> !c '' -> unmarked New succeeds
{
    my ( $xml1, $e1 ) = run_mode( 'process', P22 => 'FBrf0200190', P11d => '10.2/B', 'P11d.upd' => 'c' );
    unlike( $e1, qr/ERROR:/, '!c orig->B ok' );
    my ( $xml2, $e2 ) = run_mode( 'process', P22 => 'FBrf0200190', P11d => '10.2/B' );
    unlike( $e2, qr/ERROR:/, 'unmarked repeat B after !c orig->B ok' );

    my ( $xml3, $e3 ) = run_mode( 'process', P22 => 'FBrf0200191', P11d => '', 'P11d.upd' => 'c' );
    unlike( $e3, qr/ERROR:/, 'blank !c ok' );
    my ( $xml4, $e4 ) = run_mode( 'process', P22 => 'FBrf0200191', P11d => '10.3/New' );
    unlike( $e4, qr/ERROR:/, 'unmarked New after blank !c ok' );
}

# 5. Double !c in one load deletes Chado row once, then only in-load B
{
    my ( $xml1 ) = run_mode( 'process', P22 => 'FBrf0200192', P11d => '10.4/B', 'P11d.upd' => 'c' );
    like( $xml1, qr/10\.1111\/first/, 'first !c deletes Chado row' );
    my ( $xml2 ) = run_mode( 'process', P22 => 'FBrf0200192', P11d => '10.4/C', 'P11d.upd' => 'c' );
    unlike( $xml2, qr/10\.1111\/first/, 'second !c does not re-delete Chado row' );
    like( $xml2, qr/<pub_dbxref op="delete">.*10\.4\/B/s, 'second !c deletes in-load B' );
}

# 6. Historical (non-current) row reactivation emits is_current=true
{
    my ( $xml, $err ) = run_mode( 'process', P22 => 'FBrf0200194', P11d => '10.9999/historical' );
    unlike( $err, qr/ERROR:/, 'historical non-current DOI does not block addition' );
    like( $xml, qr/10\.9999\/historical.*<is_current>true<\/is_current>/s, 'reactivation sets is_current=true' );
}

# 7. DBI errors fail loudly in BOTH non-!c guard and first-!c deletion lookup
{
    $inject_exec_fail = 1;
    my ( undef, undef, $d1 ) = run_mode( 'process', P22 => 'FBrf0195187', P11d => '10.4161/fly.4561' );
    my ( undef, undef, $d2 ) = run_mode( 'process', P22 => 'FBrf0195187', P11d => '10.4161/fly.4561', 'P11d.upd' => 'c' );
    $inject_exec_fail = 0;
    like( $d1, qr/DBI execute failed/, 'non-!c execute failure is fatal' );
    like( $d2, qr/DBI execute failed/, '!c execute failure is fatal before emitting XML' );

    $inject_fetch_fail = 1;
    my ( undef, undef, $d3 ) = run_mode( 'process', P22 => 'FBrf0195187', P11d => '10.4161/fly.4561', 'P11d.upd' => 'c' );
    $inject_fetch_fail = 0;
    like( $d3, qr/DBI fetch failed/, '!c fetch failure is fatal' );
}

done_testing();
