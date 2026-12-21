#!/usr/bin/perl
# <!#FT> 2024/07/31 10:14:15.088 </#FT> 

use strict;
use warnings;
use DateTime;
use Time::Local qw(timegm);

sub ABC_Get_Regions
{
	my ($debuglevel, $ua, $region, $fetchtv_regions) = @_;
	my @fvregions = ();
	my $return_hash;
	my @return_regions = ();
	my %state_mapping =  ( 
		'TAS' => {'full_state_name' => 'Tasmania', 'timezone' => 'Australia/Hobart'},
		'QLD' => {'full_state_name' => 'Queensland', 'timezone' => 'Australia/Brisbane'},
		'NSW' => {'full_state_name' => 'New South Wales', 'timezone' => 'Australia/Sydney'},
		'SA' => {'full_state_name' => 'South Australia', 'timezone' => 'Australia/Adelaide'},
		'NT' => {'full_state_name' => 'Northern Territory', 'timezone' => 'Australia/Darwin'},
		'WA' => {'full_state_name' => 'Western Australia', 'timezone' => 'Australia/Perth'},
		'ACT' => {'full_state_name' => 'Canberra', 'timezone' => 'Australia/Sydney'},
		'VIC' => {'full_state_name' => 'Victoria', 'timezone' => 'Australia/Melbourne'},
	);

	my $url = "https://www.abc.net.au/tv/epg/scripts/settings.js";
	my $res = geturl($debuglevel, $ua, $url, 3);
	die("Unable to connect to ABC (buildregions).\n") if (!$res->is_success);
	my $data = $res->decoded_content;
	my @abc_regions = ();
	if ($data =~ /regions\s*:\s*\[(.*?)\]/s)
	{
		my $regions_block = $1;
		while ($regions_block =~ /\{[^}]*['"]?\bid['"]?\s*:\s*['"]([^'"]+)['"][^}]*\}/g)
		{
			push(@abc_regions, { id => $1 });
		}
	}
	die("Unable to parse ABC regions from $url (buildregions).\n") if (!@abc_regions);
	my $abc_region_json = { regions => \@abc_regions };

	foreach my $fetch_region_data (@$region)
	{	
		foreach my $fetchtv_region (@$fetchtv_regions)
		{		
			my $found = 0;
			
			foreach my $abc_region_data (@{$abc_region_json->{regions}})
			{
				my $tmpname = $fetch_region_data->{region_name};
				$tmpname =~ s/\s//g;
				if  ( ($tmpname eq $abc_region_data->{id}) and ($fetch_region_data->{region_number} eq $fetchtv_region)) 
				{
					$found = 1;
					my $regiondefined = 0;
					my $counter = 0;
					foreach my $tmpregion (@return_regions)
					{
						if ( (defined($return_regions[$counter]->{id})) and ($return_regions[$counter]->{id} eq $abc_region_data->{id}))
						{
							push(@{$return_regions[$counter]->{region_number}}, $fetchtv_region);
							$regiondefined = 1;
							$return_hash->{$abc_region_data->{id}}->{$fetchtv_region} = 1;
						}
						$counter++;
					}
					if (!$regiondefined)
					{
						$return_regions[$counter]->{id} = $abc_region_data->{id};
						$return_regions[$counter]->{timezone} = $state_mapping{$fetch_region_data->{state}}->{timezone};	
						push(@{$return_regions[$counter]->{region_number}}, $fetchtv_region);
						$return_hash->{$abc_region_data->{id}}->{$fetchtv_region} = 1;
					} 
				}			
			}	
			if ( ($fetch_region_data->{region_number} eq $fetchtv_region) and !$found) 
			{
				my $regiondefined = 0;
				my $counter = 0;
					foreach my $tmpregion (@return_regions)
					{
						if ((defined($return_regions[$counter]->{id})) and ($return_regions[$counter]->{id} eq $state_mapping{$fetch_region_data->{state}}->{full_state_name}))
						{
							push(@{$return_regions[$counter]->{region_number}}, $fetchtv_region);
							$return_hash->{$state_mapping{$fetch_region_data->{state}}->{full_state_name}}->{$fetchtv_region} = 1;
							$regiondefined = 1;
						}
						$counter++;
					}					
					if (!$regiondefined)
					{
						$return_regions[$counter]->{id} = $state_mapping{$fetch_region_data->{state}}->{full_state_name};
						$return_regions[$counter]->{timezone} = $state_mapping{$fetch_region_data->{state}}->{timezone};	
						push(@{$return_regions[$counter]->{region_number}}, $fetchtv_region);
						$return_hash->{$state_mapping{$fetch_region_data->{state}}->{full_state_name}}->{$fetchtv_region} = 1;

					} 
			}
		}
	}
	return $return_hash, \@return_regions;
}

sub ABC_Get_EPG
{
	my ($debuglevel, $ua, $regiondata, $numdays) = @_;
	my $guidedata = {};
	my $json = JSON->new->utf8(1)->relaxed(1)->allow_nonref(1);
	my %tz_day_offset;

	foreach my $regioninfo (@$regiondata)
	{
		my $region = $regioninfo->{id};
		my $abc_region_tz = $regioninfo->{timezone};
		my $dt = DateTime->today( time_zone => $abc_region_tz );
		my @epg;
		my $programcount = 0;
		for (my $day = 0; $day <= $numdays; $day++)
		{
			my $date = $dt->ymd;
			my $url = "https://cdn.iview.abc.net.au/epg/processed/".$region."_".$date.".json";
			my $res = geturl($debuglevel, $ua, $url, 3);
			if (!$res->is_success)
			{
				die("\n(getepg) FATAL: Unable to connect to ABC for $url (".$res->code.")\n");
			}
			my $data = $res->decoded_content( charset => 'none' );
			my $tmpdata;
			eval
			{
				$tmpdata = $json->decode($data);
				1;
			} or do {
				warn("\n(getepg) WARNING: Failed to decode ABC JSON for $url: $@\n");
			};
			push(@epg, $tmpdata) if (defined($tmpdata) && ref($tmpdata) eq 'HASH' && defined($tmpdata->{schedule}));
			$dt->add( days => 1 );
		}
		foreach my $epgday (@epg)
		{
			foreach my $sched (@{$epgday->{schedule}})
			{
				next if (!defined($sched->{listing}) || ref($sched->{listing}) ne 'ARRAY');
				foreach my $tmplisting (@{$sched->{listing}})
				{
					my $start_seconds = 0;
					my $st = $tmplisting->{start_time};
					if (defined($st) && $st =~ /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})/)
					{
						my ($y, $m, $d, $H, $M, $S) = ($1, $2, $3, $4, $5, $6);
						my $day_key = "$abc_region_tz|$y-$m-$d";
						if (!exists $tz_day_offset{$day_key})
						{
							my $o_start = DateTime->new(year => $y, month => $m, day => $d, hour => 0, minute => 0, second => 0, time_zone => $abc_region_tz)->offset;
							my $o_end   = DateTime->new(year => $y, month => $m, day => $d, hour => 23, minute => 59, second => 59, time_zone => $abc_region_tz)->offset;
							$tz_day_offset{$day_key} = ($o_start == $o_end) ? $o_start : undef;
						}
						if (defined($tz_day_offset{$day_key}))
						{
							$start_seconds = timegm($S, $M, $H, $d, $m - 1, $y - 1900) - $tz_day_offset{$day_key};
						}
						else
						{
							eval {
								$start_seconds = DateTime->new(year => $y, month => $m, day => $d, hour => $H, minute => $M, second => $S, time_zone => $abc_region_tz)->epoch;
								1;
							};
						}
					}

					my $entry = {
						title         => $tmplisting->{title},
						repeat        => $tmplisting->{repeat},
						start_seconds => $start_seconds,
						show_type     => $tmplisting->{show_type},
					};
					$entry->{subtitle} = $tmplisting->{episode_title} if defined($tmplisting->{episode_title});
					$entry->{rating}   = $tmplisting->{rating}        if defined($tmplisting->{rating});

					if (defined($tmplisting->{series_num}))
					{
						$entry->{season} = $tmplisting->{series_num};
					}
					elsif (defined($tmplisting->{series}))
					{
						$entry->{season} = $tmplisting->{series};
					}
					if (defined($tmplisting->{episode_num}))
					{
						$entry->{episode} = $tmplisting->{episode_num};
					}
					elsif (defined($tmplisting->{episode}))
					{
						$entry->{episode} = $tmplisting->{episode};
					}

					$guidedata->{$region}->[$programcount] = $entry;
					$programcount++;
				}
			}
		}
	}

	return $guidedata;
}

return 1;