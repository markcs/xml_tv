#!/usr/bin/perl
# xmltv.net Australian xmltv epg creater
# <!#FT> 2023/04/20 15:47:20.516 </#FT> 

use strict;
use warnings;

use JSON;
use LWP::UserAgent;
use HTTP::Message;
use Getopt::Long;
use XML::Writer;
use Data::Dumper;
use String::Similarity;
use Config::Tiny;
use File::Basename;
use Encode qw(encode_utf8);
use IO::Compress::Gzip qw(gzip $GzipError);

our $auepg_version = "# <!#FT> 2023/04/20 15:47:20.516 </#FT>";
$auepg_version =~ s/.*FT>\s(.*)\s<\/.*/$1/;

main: 
{
	my $dirname = dirname(__FILE__);
	require "$dirname/abc_epg.pl";
	require "$dirname/fetch_epg.pl";

	my $identifier = "auepg.com.au";
	my %duplicate_channels = ();
	my $duplicated_channels = {};
	my %extra_channels = ();
	my %exclude_channels = ();
	my $Config;
	my @fetchtv_regions; 

	my $ua = LWP::UserAgent->new( keep_alive => 4, timeout => 30 );
	$ua->agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:67.0) Gecko/20100101 Firefox/67.0");
	$ua->default_header( 'Accept-Charset'  => 'utf-8' );
	$ua->default_header( 'Accept-Language' => 'en-AU,en;q=0.9' );
	$ua->default_header( 'Accept-Encoding' => scalar HTTP::Message::decodable() );
	$ua->cookie_jar( {} );

	my ($configfile, $debuglevel, $log, $pretty, $fetchtv_region, $numdays, $output, $help) = (undef, 0, undef, 1, 0, 7, undef, undef);
	GetOptions
	(
		'config=s'			=> \$configfile,
		'debuglevel=s'		=> \$debuglevel,
		'log=s'				=> \$log,
		'pretty'			=> \$pretty,
		'region=s'			=> \$fetchtv_region,
		'numdays=s'			=> \$numdays,
		'output=s'			=> \$output,
		'help'				=> \$help,
	) or die("Syntax Error!  Try $0 --help");

	my $fua = fetch_authenticate($ua);

	UsageAndHelp($debuglevel, $fua) if ($help);

	my ($fetch_regions, $fetch_all_channels) = fetch_channels($debuglevel, $fua);

	if (defined($configfile)) {
		$Config = Config::Tiny->read( $configfile );
		die($Config::Tiny::errstr."\n") if ($Config::Tiny::errstr ne "");
		$log = $Config->{main}->{log} if (defined($Config->{main}->{log}));
		$debuglevel = $Config->{main}->{debuglevel} if (defined($Config->{main}->{debuglevel}));	
		$pretty = ToBoolean($Config->{main}->{pretty}) if (defined($Config->{main}->{pretty}));	
		$numdays = $Config->{main}->{days} if (defined($Config->{main}->{days}));
		$output = $Config->{main}->{output} if (defined($Config->{main}->{output}));
		$fetchtv_region = $Config->{main}->{region} if (defined($Config->{main}->{region}));	
		if ($fetchtv_region =~ /all/i) 
		{
			foreach my $region (@$fetch_regions)
			{
				$fetchtv_region = "ALL";
				push(@fetchtv_regions, $region->{region_number})
			}
		}
		else
		{
			@fetchtv_regions = split(/,/,$fetchtv_region);
		}	
		foreach my $region (@fetchtv_regions)
		{
			#exclude channels section			
			my $sectionname = "$region-excludechannels";
			if ((defined($Config->{$sectionname})) and ((keys %{$Config->{$sectionname}}) > 0))
			{
				%exclude_channels = %{$Config->{$sectionname}};
				while (my ($key, $channelids) = each %exclude_channels)
				{
					my @ids = split(/,/, $channelids);
					my %id_set = map { $_ => 1 } @ids;
					for(my $count=0; $count < scalar(@$fetch_all_channels); $count++)
					{
						if ($id_set{$fetch_all_channels->[$count]->{epg_id}})
						{
							@{$fetch_all_channels->[$count]->{regions}} = grep { $_ ne $region } @{$fetch_all_channels->[$count]->{regions}};
						}
					}
				}
			}
			#extra channels section
			$sectionname = "$region-extrachannels";
			if ((defined($Config->{$sectionname})) and ((keys %{$Config->{$sectionname}}) > 0))
			{
				%extra_channels = %{$Config->{$sectionname}};
				while (my ($newlcn, $value) = each %extra_channels)
				{
					my @region_lcn = split(/-/, $value); #$region_lcn[0] = region, region_lcn[1] = lcn
					my @channel_exists = grep { $_->{'lcn'} eq $newlcn } @{$fetch_all_channels};
					my $found = 0;
					foreach my $channel (@channel_exists)
					{
						#print Dumper $channel;
						foreach my $channel_regions (@{$channel->{regions}})
						{
							if ($channel_regions eq $region)
							{
								warn("Not adding extra LCN = $newlcn as it already exists for region number $region\n");
								$found = 1;
								last;
							}
						}
					}
					if (!$found) #channel doesn't exist in this region.  Add it from the other region as per config
					{
						for(my $count=0; $count < scalar(@$fetch_all_channels); $count++)
						{
							#if ($channel->{lcn} eq $region_lcn[1])
							if ($fetch_all_channels->[$count]->{lcn} eq $region_lcn[1])
							{
								foreach my $channel_regions (@{$fetch_all_channels->[$count]->{regions}})
								{
									if ($channel_regions eq $region_lcn[0])
									{
										my $tmpdata = { %{$fetch_all_channels->[$count]} };
										$tmpdata->{lcn} = $newlcn;
										$tmpdata->{regions} = [ int($region) ];
										push(@{$fetch_all_channels}, $tmpdata);
									}
								}
							}
						}
					}
				}
			}
			#duplicate channels section
			$sectionname = "$region-duplicate";
			if ((defined($Config->{$sectionname})) and ((keys %{$Config->{$sectionname}}) > 0))
			{
				%duplicate_channels = %{$Config->{$sectionname}};
				while (my ($key, $value) = each %duplicate_channels)
				{
					if (defined($duplicated_channels->{$region}->{$value}))
					{
						$duplicated_channels->{$region}->{$value} = $duplicated_channels->{$region}->{$value}.",".$key;
					}
					else
					{
						$duplicated_channels->{$region}->{$value} = $key;
					}
				}
			}
		}
	}
	UsageAndHelp($debuglevel, $fua) if (!defined($output));
	# check input options
	my $parent_dir = -d $output ? $output : dirname($output);
	if (!-w $parent_dir)
	{
		die "Directory '$parent_dir' is not writable.\n";
	}
	
	if (!@fetchtv_regions)
	{
		if ($fetchtv_region =~ /all/i)
		{
			foreach my $region (@$fetch_regions)
			{
				push(@fetchtv_regions, $region->{region_number});
			}
		}
		else
		{
			@fetchtv_regions = split(/,/, $fetchtv_region);
		}
	}

	my $all_found = 1;
	foreach my $regionlist (@fetchtv_regions)
	{
		my $found = 0;
		foreach my $region (@$fetch_regions)		
		{
			if ($region->{region_number} eq $regionlist)
			{
				$found = 1;
				last;
			}
		}
		if (!$found)
		{
			$all_found = 0;
			last;
		}
	}	

	if ( ($fetchtv_region eq '0') or (!$all_found) )
	{
		print "=====================================\n\n";
		print "Incorrect options given\n";
		print "A region number was not found: $fetchtv_region \n" if (!$all_found);
		print "\n\n=====================================\n\n";
		UsageAndHelp($debuglevel, $fua);
	}
       
	######################

	if ( defined($log) and ($debuglevel > 0) )
	{
		my $logfile;
		$log =~ s/\/$//;
		if (-d $log) 
		{
			$logfile = $log.'/'.$fetchtv_region.".log"; 
		}
		else 
		{
			$logfile = $log;
		}  
		open (my $LOG, '>', $logfile)  || die "can't open $logfile.  Does $logfile exist?";
		open (STDERR, ">>&=", $LOG)         || die "can't redirect STDERR";
		select $LOG;
	}



	warn("\nOptions...\n\tfetchtv_region=$fetchtv_region\n\toutput=$output\n\tdays=$numdays\n\tdebuglevel=$debuglevel\n\tpretty=$pretty\n") if ($debuglevel >= 1);

	warn("\tlog=$log\n") if (defined($log) and ($debuglevel >= 1));

	print Dumper $fetch_regions if ($debuglevel >= 2);
	print Dumper $fetch_all_channels if ($debuglevel >= 2);

	my ($fetch_epgid_region_map, @fetch_channels) = fetch_region_channels($fetch_all_channels, \@fetchtv_regions);
	print Dumper $fetch_epgid_region_map if ($debuglevel >= 2);
	print Dumper @fetch_channels if ($debuglevel >= 2);

	warn("Getting Fetch TV EPG...\n") if ($debuglevel >= 1);

	my $fetch_epg = fetch_programlist($debuglevel, $fua, $fetch_all_channels, \@fetchtv_regions, $numdays);

	print Dumper $fetch_epg if ($debuglevel >= 2);

	warn("Getting Region Mapping...\n") if ($debuglevel >= 2);
	my ($abc_id_region_map, $abc_region_info) = ABC_Get_Regions($debuglevel, $ua, $fetch_regions,  \@fetchtv_regions);

	print Dumper $abc_id_region_map if ($debuglevel >= 2);
	print Dumper $abc_region_info if ($debuglevel >= 2);
	my %mappedregions = merge_regions($debuglevel, \@fetch_channels, $abc_region_info);

	warn("Getting ABC EPG...\n") if ($debuglevel >= 1);
	my $ABC_epg = ABC_Get_EPG($debuglevel, $ua, $abc_region_info, $numdays);

	warn("Combining the two EPG's... (this may take some time)\n") if ($debuglevel >= 1);

	my $combined_epg = Combine_epg($debuglevel, \@fetchtv_regions, \%mappedregions, $fetch_epg, $ABC_epg, $abc_id_region_map);
	print Dumper $combined_epg if ($debuglevel >= 2);

	PrebuildXML($debuglevel, \@fetchtv_regions, $fetch_regions, \@fetch_channels, $combined_epg, $duplicated_channels, $identifier, $pretty, $output);

};

sub merge_regions
{
	my ($debuglevel, $fetchmapping, $abcmapping) = @_;
	my %mapped;
	foreach my $channelkey (@$fetchmapping)
	{
		foreach my $fetchregion (@{$channelkey->{regions}})
		{
			
			foreach my $abckey (@$abcmapping)
			{
				foreach my $abcregion (@{$abckey->{region_number}})
				{
					if ($fetchregion eq $abcregion)
					{					
						push (@{$mapped{$channelkey->{epg_id}}}, $abckey->{id});
					}
				}
			}
		}
	}
	return %mapped;
}

sub Combine_epg
{
	my ($debuglevel, $fetch_regions, $region_mapping, $epg1, $epg2, $abc_mapping) = @_;
	my $unmatchedprograms = 0;
	my $matchedprograms = 0;

	my %allowed_abc;
	if (defined($region_mapping) && ref($region_mapping) eq 'HASH') {
		foreach my $epg_id (keys %$region_mapping) {
			foreach my $abc_id (@{$region_mapping->{$epg_id}}) {
				$allowed_abc{$epg_id}{$abc_id} = 1;
			}
		}
	}

	# Index EPG1 entries by 15-minute time slots (900 seconds)
	my %time_index;
	foreach my $id1 (keys %$epg1) {
		my $list1 = $epg1->{$id1};
		foreach my $index1 (0..$#$list1) {
			my $item1 = $list1->[$index1];
			my $start_sec = $item1->{start_seconds};
			next if !defined($start_sec);
			my $title1 = $item1->{title};
			next if !defined($title1);
			my $slot = int($start_sec / 900);
			push @{$time_index{$slot}}, {
				id1      => $id1,
				index1   => $index1,
				lc_title => lc($title1),
				len      => length($title1),
			};
		}
	}

	# Iterate over ABC EPG entries and enrich all matching Fetch TV channels in the mapped region
	foreach my $id2 (keys %$epg2)
	{
		foreach my $index2 (0..$#{$epg2->{$id2}})
		{
			my $item2 = $epg2->{$id2}->[$index2];
			my $title2 = $item2->{title};
			next if !defined($title2);
			my $start2 = $item2->{start_seconds};
			next if !defined($start2);

			my $lc2  = lc($title2);
			my $len2 = length($title2);
			my $slot = int($start2 / 900);
			my $programmatch = 0;

			foreach my $s ($slot - 1, $slot, $slot + 1) {
				next if !exists $time_index{$s};
				foreach my $cand (@{$time_index{$s}}) {
					my $id1 = $cand->{id1};
					next if (%allowed_abc && !$allowed_abc{$id1}{$id2});

					my $index1 = $cand->{index1};
					my $item1 = $epg1->{$id1}->[$index1];

					next if abs($item1->{start_seconds} - $start2) >= 900;

					my $title1 = $item1->{title};
					my $matched = ($cand->{lc_title} eq $lc2);
					if (!$matched) {
						my ($min_l, $max_l) = $cand->{len} < $len2 ? ($cand->{len}, $len2) : ($len2, $cand->{len});
						if ($max_l > 0 && $min_l * 3 >= $max_l * 2) {
							$matched = (similarity($title1, $title2) >= 0.8);
						}
					}

					if ($matched) {
						warn("MATCHED: $title1 (at index $index1 in $id1) and $title2 (at index $index2 in $id2) at $item1->{start_seconds}\n") if ($debuglevel >= 2);
						$item1->{repeat} = $item2->{repeat} if (defined($item2->{repeat}));
						$item1->{subtitle} = $item2->{subtitle} if (defined($item2->{subtitle}));
						$item1->{originalairdate} = $item2->{originalairdate} if (defined($item2->{originalairdate}));

						my (undef, undef, undef, $mday, $mon, $yr);
						if (defined($item2->{episode}) && !defined($item1->{episode})) {
							$item1->{episode} = $item2->{episode};
							warn ("\t added episode info\n") if ($debuglevel >= 2);
							if (defined($item2->{season})) {
								$item1->{season} = $item2->{season};
								warn ("\t added season info\n") if ($debuglevel >= 2);
							} else {
								(undef, undef, undef, $mday, $mon, $yr) = gmtime($item1->{start_seconds}) if !defined($yr);
								$item1->{season} = $yr + 1900;
								warn ("\t added season info for this year\n") if ($debuglevel >= 2);
							}
						}
						if (defined($item2->{rating}) && !defined($item1->{rating})) {
							$item1->{rating} = $item2->{rating};
							warn ( "\t added rating\n" ) if ($debuglevel >= 2);
						}
						if (defined($item2->{show_type}) && $item2->{show_type} !~ /movie/i) {
							(undef, undef, undef, $mday, $mon, $yr) = gmtime($item1->{start_seconds}) if !defined($yr);
							if (!defined($item1->{season})) {
								$item1->{season} = $yr + 1900;
								warn ("\t added season info (showtype not movie)\n") if ($debuglevel >= 2);
							}
							if (!defined($item1->{episode})) {
								$item1->{episode} = sprintf("%02d%02d", $mon + 1, $mday);
								warn ("\t added episode info (showtype not movie)\n") if ($debuglevel >= 2);
							}
						}
						$programmatch = 1;
					}
				}
			}
			if ($programmatch)
			{
				$matchedprograms++;
			}
			else
			{
				warn ("NOT MATCHED to ABC EPG -> channel $title2 (at index $index2 in $id2)\n") if ($debuglevel >= 2);
				$unmatchedprograms++;
			}
		}
		warn ("Update... $matchedprograms MATCHED.  $unmatchedprograms UNMATCHED.\n") if ($debuglevel >= 1);
	}
	warn ("TOTAL.... $matchedprograms MATCHED.  $unmatchedprograms UNMATCHED.\n") if ($debuglevel >= 1);
	return $epg1;
}


sub geturl
{
	my ($debuglevel, $ua, $url, $max_retries, @lwp_headers) = @_;
	$max_retries = 3 if (!(defined($max_retries)));
	my $res;
	my $retry = 1;
	my $calling_sub = (caller(1))[3] // 'main';
	while ($retry <= $max_retries)
	{
		$res = @lwp_headers ? $ua->get($url, @lwp_headers) : $ua->get($url);
		if (!$res->is_success)
		{
			warn("($calling_sub) Try $retry: Unable to connect to $url (".$res->code.")\n") if ($debuglevel >= 1);
			sleep($retry) if ($retry < $max_retries);
		}
		else
		{
			warn("($calling_sub) Try $retry: Success for $url...\n") if ($debuglevel >= 1);
			return $res;
		}
		$retry++;
	}
	return $res;
}

sub PrebuildXML
{
	my ($debuglevel, $fetchtv_region_list, $fetchtv_regions, $channels, $epg, $duplicated_channels, $identifier, $pretty, $outputfile) = @_;
	warn("Starting to build the XML...\n") if ($debuglevel >= 1);
	my $base_output = $outputfile;
	if (-d $base_output && $base_output !~ m{/$})
	{
		$base_output .= '/';
	}
	foreach my $fetchtv_region (@$fetchtv_region_list)
	{
		my $regionname = "";
		foreach my $region (@$fetchtv_regions)
		{
			if ($region->{region_number} eq $fetchtv_region)
			{
				$regionname = $region->{region_name};
				last;
			}
		}
		print "Region ".$fetchtv_region." - ".$regionname." Num Regions: ".scalar(@$fetchtv_region_list)."\n" if ($debuglevel >= 2);
		my @fetch_channels = fetch_single_region_channels($channels, $fetchtv_region);
		my @fetch_epg = fetch_filter_epg(\@fetch_channels, $epg, $fetchtv_region);

		warn("Duplicating channels and EPG\n") if ($debuglevel >= 1);
		my $dup_channels = duplicate($debuglevel, \@fetch_channels, $duplicated_channels, $fetchtv_region);
		my $dup_epg = duplicate($debuglevel, \@fetch_epg, $duplicated_channels, $fetchtv_region);

		$regionname =~ s/[\/\s]/_/g;
		my ($filename, $dirs, $suffix) = fileparse($base_output, qr"\.(?:xml\.gz|[^.]+)$");
		$suffix = ".xml" if ($suffix eq "");
		$filename = $regionname if ((scalar(@$fetchtv_region_list) > 1) or ($filename eq ""));
		my $region_outputfile = $dirs.$filename.$suffix;
		warn("Setting outputfile to  $region_outputfile\n") if ($debuglevel >= 1);

		buildXML($debuglevel, $dup_channels, $dup_epg, $fetchtv_region, $identifier, $pretty, $region_outputfile);
	}
	return;
}

sub buildXML
{
	my ($debuglevel, $channels, $epg, $region, $identifier, $pretty, $outputfile) = @_;
	my $message = "http://xmltv.net";
	my $xml_output = "";
	my $XML = XML::Writer->new( OUTPUT => \$xml_output, DATA_MODE => ($pretty ? 1 : 0), DATA_INDENT => ($pretty ? 8 : 0) );
	$XML->xmlDecl("UTF-8");
	$XML->doctype("tv", undef, "xmltv.dtd");
	$XML->startTag('tv', 'source-info-name' => $message, 'generator-info-url' => "http://www.xmltv.org/");

	warn("Building the channel list...\n") if ($debuglevel >= 1);
	printchannels($region, $channels, $identifier, \$XML);
	printepg($epg, $identifier, \$XML);
	warn("Finishing the XML...\n") if ($debuglevel >= 1);
	$XML->endTag('tv');
	$XML->end();

	my $xml_bytes = encode_utf8($xml_output);
	if ($outputfile =~ /\.gz$/i)
	{
		warn("Writing gzipped xmltv guide to $outputfile...\n") if ($debuglevel >= 1);
		my $fh_gzip = IO::Compress::Gzip->new($outputfile)
			or die("Unable to open $outputfile for gzip writing: $GzipError\n");
		print $fh_gzip $xml_bytes;
		close $fh_gzip;
	}
	else
	{
		warn("Writing xmltv guide to $outputfile...\n") if ($debuglevel >= 1);
		open my $fh, '>:raw', $outputfile or die("Unable to open $outputfile file for writing: $!\n");
		print $fh $xml_bytes;
		close $fh;
	}
	return;
}

sub printchannels
{
	my ($region, $channels, $identifier, $XMLRef) = @_;
	my $id;
	foreach my $channel (@$channels)
	{
		$id = $channel->{epg_id}.$identifier;
		${$XMLRef}->startTag('channel', 'id' => $id);
		${$XMLRef}->dataElement('display-name', $channel->{name});
		${$XMLRef}->dataElement('lcn', $channel->{lcn});
		if (defined($channel->{icon}))
		{
			my $uri = URI->new( $channel->{icon} );
			$uri->query_form(region => $region, auepgversion => $auepg_version, xmldate => time);
			${$XMLRef}->emptyTag('icon', 'src' => $uri);		
		}
		${$XMLRef}->endTag('channel');
	}
	return;
}

sub printepg
{
	my ($epg, $identifier, $XMLRef) = @_;
	foreach my $items (@$epg)
	{
		my $movie = 0;
		my $originalairdate = "";
		${$XMLRef}->startTag('programme', 'start' => "$items->{start}", 'stop' => "$items->{stop}", 'channel' => $items->{epg_id}.$identifier);
		${$XMLRef}->dataElement('title', sanitizeText($items->{title}));
		${$XMLRef}->dataElement('sub-title', sanitizeText($items->{subtitle})) if (defined($items->{subtitle}));
		${$XMLRef}->dataElement('desc', sanitizeText($items->{desc})) if (defined($items->{desc}));
		${$XMLRef}->dataElement('category', sanitizeText($items->{category})) if (defined($items->{category}));
		my $iconurl = $items->{icon};
		if (defined $iconurl)
		{
			$iconurl =~ s/\s/\%20/g;
			${$XMLRef}->emptyTag('icon', 'src' => $iconurl);
		}
		if (defined($items->{season}) && defined($items->{episode}))
		{
			my $episodeseries = sprintf("S%0.2dE%0.2d",$items->{season}, $items->{episode});
			${$XMLRef}->dataElement('episode-num', $episodeseries, 'system' => 'SxxExx');
			my $series = $items->{season} - 1;
			my $episode = $items->{episode} - 1;
			$series = 0 if ($series < 0);
			$episode = 0 if ($episode < 0);
			$episodeseries = "$series.$episode.";
			${$XMLRef}->dataElement('episode-num', $episodeseries, 'system' => 'xmltv_ns') ;
		}
		if (defined($items->{imdb}))
		{
			${$XMLRef}->dataElement('episode-num', "title/tt".$items->{imdb}, 'system' => 'imdb.com');
		}

		${$XMLRef}->dataElement('episode-num', $items->{originalairdate}, 'system' => 'original-air-date') if (defined($items->{originalairdate}));

		if (defined($items->{quality}))
		{
			${$XMLRef}->startTag('video');
			${$XMLRef}->dataElement('quality', sanitizeText($items->{quality}));
			${$XMLRef}->endTag('video');
		}

		${$XMLRef}->emptyTag('previously-shown') if (defined($items->{repeat}) and ($items->{repeat})) ;
		
		${$XMLRef}->emptyTag('premiere') if (defined($items->{premiere}));

		if (defined($items->{rating}))
		{
			${$XMLRef}->startTag('rating');
			${$XMLRef}->dataElement('value', $items->{rating});
			${$XMLRef}->endTag('rating');
		}
		${$XMLRef}->endTag('programme');
	}
	return;
}

sub sanitizeText
{
	my $t = shift;
	return '' if !defined($t);
	$t =~ s/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/ /g;
	$t =~ s/^\s+//;
	$t =~ s/\s+$//;
	return $t;
}

sub duplicate
{
	my ($debuglevel, $data, $duplicate_channels, $region) = @_;
	return $data if (!defined($duplicate_channels->{$region}));

	my $duplicates = $duplicate_channels->{$region};
	foreach my $lcn_to_find (keys %$duplicates) {
		my @duplcns = split(/,/, $duplicates->{$lcn_to_find});
		foreach my $duplcn (@duplcns)
		{
			my @dupexists = grep { $_->{'lcn'} eq $duplcn } @{$data};
			if (scalar(@dupexists) == 0)
			{
				my @matching_elements = grep { $_->{'lcn'} eq $lcn_to_find } @{$data};
				warn("Duplicating lcn $lcn_to_find to $duplcn\n") if ($debuglevel >= 1);
				foreach my $data_to_clone (@matching_elements)
				{
					my $newref = { %$data_to_clone };
					$newref->{lcn} = $duplcn;
					$newref->{epg_id} = $duplcn."-".$newref->{epg_id};
					push @$data, $newref;
				}
			}
			else
			{
				warn("Skipping duplicating data found for region $region, LCN = $duplcn. Duplicate definition found or data already exists\n");
			}
		}
	}
	return $data;
}

sub ToBoolean
{
	my $value = shift;
	if (($value eq 1) or ($value =~ /^true$/i))
	{
		return 1;
	}
	return 0;
}

sub UsageAndHelp
{
	my ($debuglevel, $ua) = @_;
	my ($fetch_regioninfo, $dummy) = fetch_channels($debuglevel, $ua);
	my $configurl = "https://raw.githubusercontent.com/markcs/xml_tv/markcs-testing/au_epg/configs/epg.conf";
	my $result = geturl($debuglevel, $ua, $configurl);
	my $configdefinition = $result->decoded_content;
	$configdefinition =~ s/\n/\n\t/g;

	my $text = "==================================================\nUsage:\n"
                . "\t$0 --config=<configuration filename> [--help|?] ]\n"
				. "\n\n\tThe format of the configuration file is\n"
                . "\n\n";
	print $text;
	print "\t$configdefinition";
	print "\n==================================================\n";
	print "<region> is one of the following values:\n";
	for (my $count = 0; $count < @$fetch_regioninfo; $count++)
	{
		print "\t$fetch_regioninfo->[$count]->{region_number} = $fetch_regioninfo->[$count]->{region_name}, $fetch_regioninfo->[$count]->{state}\n";
	}
	exit();
}
