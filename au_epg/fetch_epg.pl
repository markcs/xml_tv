#!/usr/bin/perl
# <!#FT> 2023/04/10 22:09:19.301 </#FT> 

use strict;
use warnings;
use Time::HiRes qw(usleep);


sub fetch_authenticate
{
    my ($ua) = @_;
    my $url = 'https://www.fetchtv.com.au/v3/authenticate';
    my $form = [
        "activation_code" => "wwdwnkxev2",
    ];
    my $res = $ua->post( $url, Content => $form);
    if (!$res->is_success)
    {
        die("FATAL: Unable to authenticate with Fetch TV (".$res->status_line.")\n");
    }
    return $ua;
}

sub fetch_channels
{
    my ($debuglevel, $ua) = @_;
    my $url = 'https://www.fetchtv.com.au/v4/epg/channels';
    my $res = geturl($debuglevel, $ua, $url, 3);
    if (!$res->is_success)
    {
        die("FATAL: Unable to fetch Fetch TV channels from $url (".$res->status_line.")\n");
    }
    my $channels = $res->decoded_content( charset => 'none' );
    my $tmpdata;
    my @channeldata;
    my $channelcount = 0;
    eval
    {
        $tmpdata = JSON->new->utf8(1)->relaxed(1)->allow_nonref(1)->decode($channels);
        1;
    } or die("FATAL: Failed to decode Fetch TV channels JSON: $@\n");
    my @channelids = @{$tmpdata->{channel_ids}};
    my @regionlist;
    my $region_count = 0;
    foreach my $region_number (keys %{$tmpdata->{region_details}} )
    {
        my $region_data = $tmpdata->{region_details}{$region_number};        
        $regionlist[$region_count]->{region_number} = $region_number;
        $regionlist[$region_count]->{region_name} = $tmpdata->{region_details}{$region_number}[1];
        $regionlist[$region_count]->{state} = $tmpdata->{region_details}{$region_number}[0];
        $region_count++;
    }

    foreach my $channel_id (@channelids) 
    {
        my $founddvb = 0;
        foreach my $source (@{$tmpdata->{channels}{$channel_id}->{sources}})
        {
            if ($source->{type} eq "dvb")
            {               
               $channeldata[$channelcount]->{icon} = 'https://xmltv.net/icons/auepg/'.$tmpdata->{channels}{$channel_id}->{epg_id}.'.png';
               $channeldata[$channelcount]->{lcn} = $source->{lcn};
               $channeldata[$channelcount]->{name} = $tmpdata->{channels}{$channel_id}->{description};
               $channeldata[$channelcount]->{regions} = $tmpdata->{channels}{$channel_id}->{regions};
               $channeldata[$channelcount]->{epg_id} = $tmpdata->{channels}{$channel_id}->{epg_id};
               $founddvb = 1;
            }
        }
        $channelcount++ if ($founddvb);
    }
    return \@regionlist, \@channeldata;
}

sub fetch_region_epgids
{
    my ($channellist, $regions) = @_;
    my @epg_ids;

    foreach my $channel (@$channellist)
    {        
        foreach my $region (@$regions)
        {
            foreach my $channel_region (@{$channel->{regions}})
            {
                if ($channel_region eq $region)
                {
                    push(@epg_ids, $channel->{epg_id});
                }
            }
        }
    }
    return \@epg_ids;
}

sub fetch_region_channels
{
    my ($channellist, $regions) = @_;
    my @returnchannels;
    my $channelhash;
    my %regionlcns;
    my %epgidnames;

    foreach my $channel (@$channellist)
    {
        my $epgid = $channel->{epg_id};
        my $lcn = $channel->{lcn};
        $epgidnames{$epgid} = $channel->{name};
        foreach my $region (@$regions)
        {
            foreach my $channel_region (@{$channel->{regions}})
            {                        
                if ($channel_region eq $region)
                {
                    $channelhash->{$epgid}->{$region} = 1;
                    my $found = 0;
                    foreach my $tmpchannel (@returnchannels)
                    {
                        $found = 1 if ($tmpchannel->{epg_id} eq $epgid)
                    }
                    push(@returnchannels, $channel) if (!$found);
                    if ((!defined($regionlcns{$region}{$lcn})) or ($regionlcns{$region}{$lcn} !~ /$epgid/))
                    {
                        if (!defined($regionlcns{$region}{$lcn}))
                        {
                            $regionlcns{$region}{$lcn} = $epgid;
                        }
                        else
                        {
                            $regionlcns{$region}{$lcn} = $regionlcns{$region}{$lcn}.",".$epgid;
                        }
                    }           
                }
            }
        }
    }
    my $founddups = 0;
    # warn if duplicate LCN's found for the region(s)
    while (my ($region, $lcnhash) = each %regionlcns)
    {
        while (my ($lcn, $epgids) = each %$lcnhash)
        {
            if ($epgids =~ /,/)
            { 
                my @epgidlist = split(/,/,$epgids);
                my $string = "";
                foreach my $id (@epgidlist)
                {                    
                    $epgidnames{$id} =~ s/,/ /g;
                    #$string = $string.",".$id.",".$epgidnames{$id};
                    $string = $string."\n\t".$id." = ".$epgidnames{$id};
                }
                warn("Region $region has duplicate LCN's = $lcn defined for channels with the following id's$string\n\n");
                #warn("$region,$lcn$string");
                $founddups = 1;
            }
        }
    }
    warn("This is a warning only.\nYou can exclude duplicate channels in the configuration file in the 'excludechannels' section to remove this warning\n\n") if ($founddups);
    return $channelhash, @returnchannels;
}

sub fetch_single_region_channels
{
    my ($channellist, $region) = @_;
    my @returnchannels;
    foreach my $channel (@$channellist)
    {
        foreach my $channel_region (@{$channel->{regions}})
        {                        
            if ($channel_region eq $region)
            {
                push(@returnchannels, $channel);
            }
        }

    }
    return @returnchannels;
}

sub fetch_filter_epg
{
    my ($channellist, $fullepg, $region) = @_;
    my @returnepg;
    my @channels = fetch_single_region_channels($channellist, $region);    
    foreach my $channelinfo (@channels)
    {            
            foreach my $programinfo (@{$fullepg->{$channelinfo->{epg_id}}})
            {
                push (@returnepg, $programinfo);
            }       
    }    
    return @returnepg;
}

sub fetch_epgid_to_lcn
{
    my ($channellist, $epgid) = @_;
    my $lcn;
    foreach my $channel (@$channellist)
    {           
        if ($channel->{epg_id} eq $epgid)
        {
            return $channel->{lcn};
        }        
    }
    return 0;    
}

sub uniq { my %seen; grep !$seen{$_}++, @_ }

sub fetch_programlist
{
    my ($debuglevel, $ua, $all_channels, $inputregions, $numdays) = @_;
    my $epg_all_list = fetch_region_epgids($all_channels, $inputregions);
    print Dumper $epg_all_list if ($debuglevel >= 2);
    my @epg_list = uniq(@$epg_all_list);
    my $epoch_time_now = time();
    my $json = JSON->new->utf8(1)->relaxed(1)->allow_nonref(1);
    my %epgid_to_lcn;
    foreach my $channel (@$all_channels)
    {
        $epgid_to_lcn{$channel->{epg_id}} = $channel->{lcn} if (!exists $epgid_to_lcn{$channel->{epg_id}});
    }
    my $program_fields;
    my $guidedata = {};
    my %channelprogramcounter;
    my $max_epgids = 50;
    my $totalprogramcount = 0;
    my %fetch_rating_scale = (
                    '20' => 'G',
                    '40' => 'PG',
                    '60' => 'M',
                    '65' => 'MA 15+',
                    '70' => 'R 18+',
                    );
    for (my $epg_count = 0; $epg_count < scalar(@epg_list); $epg_count = $epg_count + $max_epgids)
    {
        my $epg_list_start = $epg_count;
        my $epg_list_end = $epg_count + $max_epgids - 1;
        if ( $epg_list_end > $#epg_list )
        {
            $epg_list_end = $#epg_list;
        }
        my @epg_ids = @epg_list[$epg_list_start..$epg_list_end];
        my $epg_ids = join('%2C', @epg_ids);
        my $blocknum = int($epoch_time_now/86400);
        my $block = "24-".$blocknum;
        my $url = "https://www.fetchtv.com.au/v2/epg/programslist?channel_ids=".$epg_ids."&block=".$block."&count=".$numdays."&extended=1";
        my $res = geturl($debuglevel, $ua, $url, 3);
        if (!$res->is_success)
        {
            die("FATAL: Unable to fetch Fetch TV program list from $url (".$res->status_line.")\n");
        }
        my $data = $res->decoded_content( charset => 'none' );
        my $tmpdata;
        eval
        {
            $tmpdata = $json->decode($data);
            1;
        } or die("FATAL: Failed to decode Fetch TV program list JSON: $@\n");
        print Dumper $tmpdata if ($debuglevel >= 3);
        $program_fields = {};
        for( my $fieldcount = 0; $fieldcount < @{$tmpdata->{__meta__}->{program_fields}}; $fieldcount++ )
        {
            $program_fields->{$tmpdata->{__meta__}->{program_fields}[$fieldcount]} = $fieldcount;
        }
        my $f_title       = $program_fields->{title};
        my $f_start       = $program_fields->{start};
        my $f_end         = $program_fields->{end};
        my $f_synopsis_id = $program_fields->{synopsis_id};
        my $f_genre       = $program_fields->{genre};
        my $f_episode_no  = $program_fields->{episode_no};
        my $f_series_no   = $program_fields->{series_no};
        my $f_series_link = $program_fields->{series_link};
        my $f_rating      = $program_fields->{rating};
        my $f_hashed_pid  = $program_fields->{hashed_program_id};
        my $synopses      = $tmpdata->{synopses} // {};

        foreach my $channel_number (keys %{$tmpdata->{channels}} )
        {
            my $lcn = $epgid_to_lcn{$channel_number} // 0;
            if (!defined($channelprogramcounter{$channel_number}))
            {
                $channelprogramcounter{$channel_number} = 0;
            }
            my $programcount = $channelprogramcounter{$channel_number};

            foreach my $programdata (@{$tmpdata->{channels}{$channel_number}})
            {
                my $start_sec = $programdata->[$f_start] / 1000;
                my $stop_sec  = $programdata->[$f_end]   / 1000;
                my ($s_sec, $s_min, $s_hr, $s_mday, $s_mon, $s_yr) = gmtime($start_sec);
                $s_yr += 1900; $s_mon += 1;
                my ($e_sec, $e_min, $e_hr, $e_mday, $e_mon, $e_yr) = gmtime($stop_sec);
                $e_yr += 1900; $e_mon += 1;

                my $entry = {
                    title         => $programdata->[$f_title],
                    epg_id        => $channel_number,
                    lcn           => $lcn,
                    start_seconds => $start_sec,
                    stop_seconds  => $stop_sec,
                    start         => sprintf("%04d%02d%02d%02d%02d%02d +0000", $s_yr, $s_mon, $s_mday, $s_hr, $s_min, $s_sec),
                    stop          => sprintf("%04d%02d%02d%02d%02d%02d +0000", $e_yr, $e_mon, $e_mday, $e_hr, $e_min, $e_sec),
                };

                if (defined($f_hashed_pid) && defined($programdata->[$f_hashed_pid]) && $programdata->[$f_hashed_pid] ne "")
                {
                    $entry->{icon} = "https://www.fetchtv.com.au/v2/epg/program/".$programdata->[$f_hashed_pid]."/image";
                }

                my $synopsis_id = $programdata->[$f_synopsis_id];
                if (defined($synopsis_id) && defined($synopses->{$synopsis_id}) && $synopses->{$synopsis_id} ne "")
                {
                    $entry->{desc} = $synopses->{$synopsis_id};
                }
                my $genre = $programdata->[$f_genre];
                $entry->{category} = $genre if (defined($genre) && $genre ne "");

                my $ep_no  = $programdata->[$f_episode_no]  // "";
                my $s_no   = $programdata->[$f_series_no]   // "";
                my $s_link = $programdata->[$f_series_link] // "";
                my $ymd_dash = sprintf("%04d-%02d-%02d", $s_yr, $s_mon, $s_mday);

                if ($ep_no ne "")
                {
                    $entry->{episode} = $ep_no;
                    $entry->{originalairdate} = $ymd_dash;
                }
                if ($s_no ne "")
                {
                    $entry->{season} = $s_no;
                }
                # A series is NOT defined, but an episode number is defined, give it a season number
                if ($s_no eq "" and $ep_no ne "")
                {
                    $entry->{season} = $s_yr;
                    $entry->{originalairdate} = $ymd_dash;
                }
                # A series is defined, but an episode number is NOT defined
                elsif ($s_no ne "" and $ep_no eq "")
                {
                    $entry->{episode} = sprintf("%02d%02d", $s_mon, $s_mday);
                    $entry->{originalairdate} = $ymd_dash;
                }
                # there is no series or episode info, but it is identified as a series by a series crid. Therefore give it info so Plex doesn't mark the show as a movie
                elsif ($s_no eq "" and $ep_no eq "" and $s_link ne "")
                {
                    $entry->{season} = $s_yr;
                    $entry->{originalairdate} = $ymd_dash;
                    $entry->{episode} = sprintf("%02d%02d", $s_mon, $s_mday);
                }

                my $rating = $programdata->[$f_rating];
                if (defined($rating) && $rating ne "" && $rating ne 0)
                {
                    if (defined($fetch_rating_scale{$rating}))
                    {
                        $entry->{rating} = $fetch_rating_scale{$rating};
                    }
                    else
                    {
                        warn("Rating $rating not defined for $programdata->[$f_title]\n");
                    }
                }

                $guidedata->{$channel_number}->[$programcount] = $entry;
                $programcount++;
                $totalprogramcount++;
                $channelprogramcounter{$channel_number}++;
            }
            warn "(fetch_programlist) Got $programcount programs for $channel_number (total $totalprogramcount)\n" if ($debuglevel >= 2);
        }
        usleep (int(rand(250)) + 500);
    }
    return $guidedata;
}

return 1;