#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use XML::DOM;

# Regression tests for !c on MP13 (parent journal) in FlyBase::Proforma::MultiPub.
# pub_relationship has no rank column, so selecting it made the lookup of existing
# parents fail and the old published_in relationship was never deleted.
# (run inside the parser image: prove -Ilib/perl5 t/multipub_mp13_bangc.t).

{
    package TestFakeSth;
    sub new { my ( $cls, $sql ) = @_; bless { sql => $sql, rows => [] }, $cls; }
    sub execute {
        my $self = shift;
        my $sql  = $self->{sql};
        if ( $sql =~ /from\s+pub_relationship/ ) {
            if ( $sql =~ /\brank\b/ ) {
                print STDERR qq{ERROR:  column "rank" does not exist\n};
                return undef;
            }
            $self->{rows} = [ ['multipub_1111'] ] if $sql =~ /'multipub_6800'/;
        }
        elsif ( $sql =~ /miniref/ && $sql =~ /New Journal/ ) {
            $self->{rows} = [ ['multipub_2222'] ];
        }
        return 1;
    }
    sub fetchrow_array {
        my $self = shift;
        my $row = shift @{ $self->{rows} };
        return unless defined $row;
        return wantarray ? @$row : $row->[0];
    }
    sub rows { return scalar @{ $_[0]->{rows} }; }
    sub finish { }
}

{
    package TestFakeDbh;
    sub new { bless {}, shift; }
    sub prepare { return TestFakeSth->new( $_[1] ); }
}

use FlyBase::Proforma::MultiPub;

sub run_process {
    my %ph  = @_;
    my $err = '';
    open my $olderr, '>&', \*STDERR or die $!;
    close STDERR;
    open STDERR, '>', \$err or die $!;
    my $pro = FlyBase::Proforma::MultiPub->new( db => TestFakeDbh->new );
    my $xml = eval { $pro->process(%ph) };
    my $died = $@;
    close STDERR;
    open STDERR, '>&', $olderr or die $!;
    return ( $xml || '', $err, $died );
}

my $delete_old = qr/<pub_relationship op="delete">(?:(?!<\/pub_relationship>).)*multipub_1111/s;

# 1. !c with a blank value deletes the existing parent and adds nothing
{
    my ( $xml, $err, $died ) = run_process( MP1 => '6800', MP3 => 'n', MP13 => '', 'MP13.upd' => 'c' );
    is( $died, '', 'blank !c does not die' );
    unlike( $err, qr/ERROR/, 'blank !c logs no ERROR' );
    like( $xml, $delete_old, 'blank !c deletes the existing parent' );
    unlike( $xml, qr/<pub_relationship>/, 'blank !c adds no parent' );
    unlike( $xml, qr/<rank>/, 'no rank element is written' );
}

# 2. !c with a new value deletes the existing parent and adds the new one
{
    my ( $xml, $err, $died ) =
      run_process( MP1 => '6800', MP3 => 'n', MP13 => 'New Journal', 'MP13.upd' => 'c' );
    is( $died, '', '!c with a value does not die' );
    unlike( $err, qr/ERROR/, '!c with a value logs no ERROR' );
    like( $xml, $delete_old, '!c with a value deletes the existing parent' );
    like( $xml, qr/<pub_relationship>.*multipub_2222/s, '!c with a value adds the new parent' );
}

# 3. Without !c the existing parent is left alone
{
    my ( $xml, undef, $died ) = run_process( MP1 => q{6800}, MP3 => q{n}, MP13 => q{New Journal} );
    is( $died, q{}, q{no !c does not die} );
    like( $xml, qr{<pub_relationship>.*multipub_2222}s, q{no !c still adds the parent} );
    unlike( $xml, qr/op="delete"/, 'no delete without !c' );
}

done_testing();
