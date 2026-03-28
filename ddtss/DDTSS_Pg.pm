#use strict;
use Pg_BDB;
use open ':encoding(UTF-8)';
use Data::Dumper;
use Text::Iconv;
use Algorithm::Diff qw(compact_diff);

use ddts_lib;

# Open DB for write mode
sub DDTSS_Open_Write {
  my $db = Pg_BDB->open_write();
  return $db;
}

# Open DB for read mode
sub DDTSS_Open_Read {
  my $db = Pg_BDB->open_read();
  return $db;
}

# close DB, undef caller reference
sub DDTSS_Close {
  $_[0]->close();
  undef $_[0];
}

sub ddtss_match {
  my($db, $prefix, $sub, $regex) = @_;
  $db->search($prefix, $sub, $regex);
}

# Get list of untranslated packages
sub DDTSS_Get_Untranslated {
  my $db = shift;
  my $lang = shift;
  my $user = shift;

  my @untranslated;

  ddtss_match($db, "$lang/packages/", sub {
    my ($key, $value) = @_;
    return unless $key =~ m,^$lang/packages/([\w.+-]+)$,;
    my $package = $1;
    return unless $value =~ /^untranslated,(\d+)/;
    my $prio = $1;

    my $lock = DDTSS_IsLocked($db, "$lang/packages/$package", $user);
    push @untranslated, [$prio, $package, $lock];
  }, "^$lang/packages/([\\w.+-]+)\$");

  @untranslated = map {
    { 'priority' => $_->[0], 'name' => $_->[1], 'is_busy' => $_->[2] }
  } sort { $b->[0] <=> $a->[0] } @untranslated;

  return \@untranslated;
}

# Get information about users
sub DDTSS_Get_Users {
  my $db = shift;
  
  my @userinfo;
  
  ddtss_match($db, "aliases/", sub {
    my ($key, $value) = @_;
    push @userinfo, [$key, $value];
  });
  
  return \@userinfo;
}

# Get list of packages for review
sub DDTSS_Get_ForReview {
  my $db = shift;
  my $lang = shift;
  my $user = shift;

  my @for_review;
  ddtss_match( $db, "$lang/packages/", sub {
    return unless $_[0] =~ m,^$lang/packages/([\w.+-]+)$,;
    my $package = $1;
    return unless $_[1] =~ /^forreview/;

    my $str = " (needs review)";
    my $owner;
    $db->get("$lang/packages/$package/owner",$owner);
    my $timestamp;
    $db->get("$lang/packages/$package/timestamp",$timestamp);
     
    my $reviewers;
    my @r;
    if ($db->get("$lang/packages/$package/reviewers", $reviewers) == 0) {
      @r = split /,/, $reviewers;
    }
    my $c = scalar(@r);
    my $reviewable = 0;
    
    if ($owner eq $user) {
      $str = " (owner, had $c)"
    } else {
      if ($c > 0) {
        if (scalar(grep {$_ eq $user} @r)) { 
          $str = " (reviewed, had $c)" 
        } else {
          $str = " (needs review, had $c)";
          $reviewable = 1;
        }
      } else {
        $str = " (needs initial review)";
        $reviewable = 1;
      }
    }
    push @for_review, [$package, $str, $reviewable, $timestamp];
  }, "^$lang/packages/([\\w.+-]+)\$" );

  @for_review = map {
    { 'name' => $_->[0], 'review_info' => $_->[1], 'is_reviewable' => $_->[2], 'timestamp' => $_->[3] }
  } sort { $a->[3] cmp $b->[3] } @for_review;

  return \@for_review;
}

# Given a package name, find the key in the database that represents the untranslated description
sub DDTSS_Untranslated_Get_Key {
  my $db = shift;
  my $lang = shift;
  my $package = shift;

  return "$lang/packages/$package/data";
}

# Does a sort of soft-lock on a key
sub DDTSS_TryLock {
  my $db = shift;
  my $key = shift;
  my $user = shift;

  if (DDTSS_IsLocked($db,$key,$user)) {
    return 1;
  }

  # May update the time
  $db->put("lock/$key", $user.",".(time()+900));
  return 0;
}

# Returns true if locked and not by you
sub DDTSS_IsLocked {
  my $db = shift;
  my $key = shift;
  my $user = shift;
  
  my $field;  
  my($lockuser,$locktime);
  if ($db->get("lock/$key", $field)) {
    $lockuser = ""; $locktime = 0
  } else {
    ($lockuser,$locktime) = split /,/, $field;
    # Hack to fix breakage by reparenting, but good check anyway
    if ($locktime !~ /^\d+$/) {
      return 0;
    }
  }
  
  if (($locktime > time()) and ($lockuser ne $user)) {
    return 1;
  }
  return 0;
}

# Release lock
sub DDTSS_Unlock {
  my $db = shift;
  my $key = shift;
  my $user = shift;
  
  my $field;
  if ($db->get("lock/$key", $field) == 0) {
    my ($lockuser,$locktime) = split /,/, $field;
    if ($lockuser eq $user) {
      $db->del("lock/$key");
    }
  }
}

sub DDTSS_Load_Wordlist {
  my $lang = shift;
  my $db = shift;
  
  # Get wordlist configuration - try URL first, then local path
  my $wordlist_url;
  my $wordlist_path = "/srv/ddtp.debian.org/ddtss/words-$lang.txt";
  
  if ($db && $db->get("$lang/config/wordlist_url", $wordlist_url) == 0 && $wordlist_url) {
    # Try to load from URL with caching
    my $cache_file = "/tmp/ddtss-wordlist-$lang.cache";
    my $cache_age = -M $cache_file if -f $cache_file;
    
    # Use cache if less than 24 hours old
    if (!$cache_age || $cache_age > 1) {
      eval {
        use LWP::Simple;
        my $content = get($wordlist_url);
        if ($content) {
          open my $cache_fh, '>', $cache_file;
          print $cache_fh $content;
          close $cache_fh;
        }
      };
    }
    
    # Try to use cached file if available
    if (-f $cache_file) {
      $wordlist_path = $cache_file;
    }
  } elsif ($db) {
    # Check for custom local path
    my $custom_path;
    if ($db->get("$lang/config/wordlist_path", $custom_path) == 0 && $custom_path) {
      $wordlist_path = $custom_path;
    }
  }
  
  my $fh;
  open $fh, $wordlist_path or return undef;
  
  my $wordlist = {};
  
  sub get_variations {
    my @a;
    my $word = lc shift;
    
    return $word if $word !~ /[\s-]/;

    my $a = $word;
    if ($a =~ s/[\s-]+/-/g) {
      push @a, $a;
    }
    $a = $word;
    if ($a =~ s/[\s-]+/ /g) {
      push @a, $a;
    }
    $a = $word;
    if ($a =~ s/[\s-]+//g) {
      push @a, $a;
    }
    return @a;
  }
  
  while (<$fh>) {
    chomp;
    my @f = split / *\t */, $_, 2;
    next unless $f[0] =~ /\w/;

    my @words = get_variations($f[0]);

    for my $word (@words) {
      -t STDERR and defined $wordlist->{$word} and print "Duplicate word: $word\n";
      $wordlist->{$word} = $f[1];
    }
  }

  return $wordlist;
}

sub DDTSS_Get_Team {
  my $db = shift;
  my $lang = shift;

  my @team;  
  ddtss_match( $db, "aliases/", sub {
    my ($key, $value) = @_;
    return if $value !~ m,^$lang$,;
    return if $key !~ m,aliases/(.*)/lastlanguage$,;
    my $user = $1;
    my $trans = 0;
    $db->get("aliases/$user/counttranslations", $trans);
    my $review = 0;
    $db->get("aliases/$user/countreviews", $review);

    push @team, [ $user, $trans, $review ];
  } );

  return \@team;  
}

sub DDTSS_Get_Translated {
  my $db = shift;
  my $lang = shift;

  my @translated;
  my $state;
  my $dbh = $db->{dbh};
  my $sth = $dbh->prepare("SELECT EXTRACT(EPOCH FROM timestamp)::integer, package, log FROM completed_translation_logs WHERE lang = ? ORDER BY timestamp DESC LIMIT 20", {});
  $sth->execute($lang);

  while (my $row = $sth->fetchrow_arrayref) {
    $state = ($row->[2] =~ /add the translation in the db/) ? "ok" : "check";
    push @translated, { 'timestamp' => $row->[0], 'name' => $row->[1], 'state' => $state };
  }

  return \@translated;
}

sub DDTSS_Get_Messages {
  my $db = shift;
  my $key = shift;
  my $num_messages = shift; # number of recent messages to get, if omitted, get all messages

  my $s_messages;
  $db->get($key, $s_messages);
  $s_messages ||= '';
  for ($s_messages) {
    s/&/&amp;/g;
    s/</&lt;/g;
    s/>/&gt;/g;
    s/"/&quot;/g;
    s/'/&#39;/g;
    s/(\r?\n)/<br>$1/g;
  }
  my @messages = split(/~,~/, $s_messages);
  my $total_messages = scalar(@messages);
  @messages = reverse(@messages);
  if ($num_messages) {
    @messages = splice(@messages, 0, $num_messages);
  }
  @messages = map {
    my ($userfrom, $timestamp, $message) = ($_ =~ /\(([\w]+)(?:,([0-9]+))?\):(.*)/s);
    {'userfrom' => $userfrom, 'timestamp' => $timestamp, 'message' => $message};
  } @messages;

  return \@messages, $total_messages;
}

# Looks for Description-<lang>.<encoding>: and recodes that to utf8
sub DDTSS_Recode {
  my $data = shift;  

  my $regex = qr/^Description-(\w+)\.([\w.-]+): (.*)\n(( .*\n)+)/m;
  unless ($data =~ /$regex/) {
    return $data;
  }

  my $lang = $1;
  my $enc = $2;
  my $short = $3;
  my $long = $4;

  eval {
    my $conv = new Text::Iconv($enc,"UTF-8");
    if (defined $conv) {
      if (defined $conv->convert($short)) {
        $short = $conv->convert($short);
      }
      if (defined $conv->convert($long)) {
        $long = $conv->convert($long);
      }
    }
  };  
  if ($@) {
    print STDERR "DDTSS_Recode error: $@\n";
  }
  $data =~ s/$regex/Description-$lang: $short\n$long/;

  return $data;
}

sub DDTSS_Check_Valid_Language {
  my $db = shift;
  my $lang = shift;

  my $langs;
  $db->get("langs", $langs);
  my @langs = split /,/,$langs;

  if (scalar(grep { $_ eq $lang } @langs)) {
    return 1;
  }
  return 0;
}

sub DDTSS_CreateDiff {
  my $str1 = shift;
  my $str2 = shift;
  my $words = shift;

  my(@str1,@str2);

  if ($words) {
    @str1 = grep { defined and length } split /\b|(\s)/, $str1;
    @str2 = grep { defined and length } split /\b|(\s)/, $str2;
  } else {
    @str1 = grep { defined and length } split /\b|(\s)|(?=[\xC0-\xF7])/, $str1;
    @str2 = grep { defined and length } split /\b|(\s)|(?=[\xC0-\xF7])/, $str2;
  }
  if (scalar(@str1) > 10_000 or scalar(@str2) > 10_000) {
    # Line-diff if too many words
    @str1 = grep { defined and length } split /(?=\n)/, $str1;
    @str2 = grep { defined and length } split /(?=\n)/, $str2;
  }
  my $diff = compact_diff( \@str1, \@str2 );

  my $changed = 0;
  my $count = scalar(@$diff)/2 - 2;

  my @res3;

  for my $c (0..$count) {
    if (not $changed) {
      push @res3, [ '', join("", @str1[ $diff->[2*$c] .. $diff->[2*$c+2] - 1 ]) ];
    } else {   
      if ($diff->[2*$c] != $diff->[2*$c+2]) {
        push @res3, [ '-', join("", @str1[ $diff->[2*$c] .. $diff->[2*$c+2] - 1 ]) ];
      }
      if ($diff->[2*$c+1] != $diff->[2*$c+3]) {
        push @res3, [ '+', join("", @str2[ $diff->[2*$c+1] .. $diff->[2*$c+3] - 1 ]) ];
      }
    }  
    $changed = not $changed;
  }
  return \@res3;
}

sub DDTSS_GetStats_Langs {
  my $db = shift;
  my $langs = shift;
  my %score;
  my @langs = split /,/,$langs;
  for my $lang (@langs) {
    $score{$lang} = $db->get_stats($lang);
  }
  return \%score;
}

sub DDTSS_GetStats {
  my $db = shift;
  my (%score,%score2);

  ddtss_match( $db, "", sub {
    my($key,$value) = @_;
    if ($key =~ m,^(\w+)/done/([\w+.-]+)$,) {
      $score{$1}{done}{$2} = 1;
    }
    if ($key =~ m,^(\w+)/packages/([\w+.-]+)$,) {
      my $lang = $1;
      my $package = $2;
      if ($value =~ /^untranslated/) {
        $score{$lang}{untranslated}{$package} = 1;
      } else {
        $score{$lang}{forreview}{$package} = 1;
      }
    }
  }, "^(\\w+)/(done|packages)/([\\w+.-]+)\$" );

  for my $lang (keys %score) {
    $score2{$lang}{done} = 0;
    $score2{$lang}{untranslated} = 0;
    $score2{$lang}{forreview} = 0;
    for my $type (keys %{ $score{$lang} }) {
      for my $package (keys %{ $score{$lang}{$type} }) {
        $score2{$lang}{$type} ++;
      }
    }
  }
  return \%score2;
}

sub DDTSS_Reparent_Owners {
  my ($db, $oldid, $newid) = @_;
  
  my @todo;
  ddtss_match( $db, "", sub {
    my($key,$value) = @_;
    return unless $key =~ m,^\w+/packages/[\w.+-]+/(owner|reviewers)$,;
    return unless $value =~ /$oldid/;

    my @r = split /,/,$value;
    my %h = map { ($_ eq $oldid)?($newid => 1):($_ => 1) } @r;

    my $newvalue = join(",", keys %h);

    -t STDERR and print STDERR "Reparent[$key]: $value => $newvalue\n";

    push @todo, [$key, $newvalue];
  }, "^\\w+/packages/[\\w.+-]+/(owner|reviewers)\$" );
    
  for my $task (@todo) {
    my($key,$value) = @$task;
    $db->put($key,$value);
  }

  return;
}

sub DDTSS_Log {
  my($db, $key, $data) = @_;

  my $log = "";
  $db->get($key, $log);

  $log .= $data."\n";

  $db->put($key, $log);

  return;
}

sub DDTSS_Unfetch {
  my ($db, $lang, $package, $desc_id) = @_;
  my $dbh = $db->{dbh};

  eval {
    $dbh->do("DELETE FROM owner_tb WHERE description_id = ? AND language = ?", undef, $desc_id, $lang);
  };
  if ($@) {
    $dbh->rollback;
  }

  my $sth = $dbh->prepare("DELETE FROM ddtss WHERE key LIKE ? or key LIKE ?", {});
  # "$lang/packages/$package" is to match the status of the package
  # "$lang/packages/$package/%"" is to match all the metadata around the translation of the package, the "/" is important
  $sth->execute("$lang/packages/$package", "$lang/packages/$package/%");

  return;
}

sub DDTSS_Get_Completed_Translation_Log {
  my ($db, $lang, $package, $timestamp) = @_;
  my $dbh = $db->{dbh};

  my ($log) = $dbh->selectrow_array("SELECT log FROM completed_translation_logs WHERE lang = '$lang' AND package = '$package' and timestamp = (to_timestamp($timestamp))", {});
  return $log;
}

###################################################
## Processing stuff

# Check the number of untranslated messages and if below the minimum, send off a request for a new one
sub process_incoming {
  my $db = DDTSS_Open_Read();
  
  my $langs;
  $db->get("langs", $langs);
  
  my @langs = split /,/,$langs;
  my( %queue, %min );
  
  for my $lang (@langs) {
    $min{$lang} = 0;
    $db->get("$lang/config/minuntranslated", $min{$lang});
    
    $queue{$lang} = 0;
    my ($key, $value);

    ddtss_match( $db, "$lang/", sub {
      my ($key, $value) = @_;
      # Found untranslated data
      if ($key =~ m,^$lang/packages/([\w.+-]+),) {
        my $package = $1;
        if ($value =~ /^untranslated/) { 
          if (DDTSS_IsLocked($db, "$lang/packages/$package", " ")) {
            $queue{$lang} += 0.25;
          } else {
            $queue{$lang}++;
          }
        }
      }
      # Found a sent request
      if ($key =~ m,^$lang/requests/,) {
        if( $value > (time() - 1800) ) {  # Request sent in the last half hour
          $queue{$lang}++;
        }
      }
    });
  }

  my $from;
  $db->get("config/clientemail",$from);
  DDTSS_Close($db);

  if (-t STDERR) {
    for my $lang (@langs) {
      print STDERR "$lang: $queue{$lang}/$min{$lang}\n";
    }
  }
  
  for my $lang (@langs) {
    while ($min{$lang} > $queue{$lang}) {
      get_untrans($lang, $from);
      $queue{$lang}++;
    }
  }
}

sub submit_one_package {
  my($lang,$package);

  $lang =  shift(@_);
  $package =  shift(@_);

  my $db = DDTSS_Open_Write();

  # Get details of translation
  my( $short,$long,$data,$trans,$owner,$reviewers,$owner_email );
  $db->get("$lang/packages/$package/short", $short );
  $db->get("$lang/packages/$package/long", $long );
  $db->get("$lang/packages/$package/data", $data );
  $db->get("$lang/packages/$package/owner", $owner );
  $db->get("$lang/packages/$package/reviewers", $reviewers );
  if ($db->get("aliases/$owner", $owner_email)) {
    $db->get("config/clientemail",$owner_email);
  }

  $reviewers ||= '';

  # Replace any middle dots with non-breaking spaces. Workaround for buggy browsers
  $long =~ s/\x{00B7}/\x{00A0}/g;
  $short =~ s/\x{00B7}/\x{00A0}/g;
    
  # Substitute translated description in, for logs
  unless ($data =~ s/^Description-[\w.-]+:(( .*)?\n)+#/Description-$lang.UTF-8: $short\n$long\n#/m) {
    print STDERR "Substitution failed for $package (lang $lang), not sending ($data)\n";
    DDTSS_Close($db);
    return;
  }

  # Extract description for submitting to db
  my $description = $data;
  unless ($description =~ s/.*^Description: ((.*?)\n.*)^Description-.*/$1/ms) {
    print STDERR "Substitution failed for $package (lang $lang), not sending ($description)\n";
    DDTSS_Close($db);
    return;
  }
  my $newshort = $2;
  $trans = "$short\n$long\n";

  # Add our data
  eval {
    $status_text = "";
    if (add_description_to_db($owner_email, $description, $trans, $lang) eq -1) {
      die "failed\n";
    }
  };
  $status_text = "Directly inserted into DB\n\n----- start:\n".
                 "Package: $package\n".
                 "Description: $newshort\n".
                 "Description-$lang: $short\n".
                 $status_text."\n$@----- end:\n";
  if (not $@) {
    DDTSS_Put_Logs($db, $lang, time(), $package, $status_text);
    $data = "# Creator: $owner\n# Reviewers: $reviewers\n".$data;
    -t STDERR and print STDERR "Sent updated description for $package ($lang)\n";
    # If worked, store result
    $db->put("$lang/done/$package", $data);
    $db->del("$lang/packages/$package");
    $db->del("$lang/packages/$package/short");
    $db->del("$lang/packages/$package/owner");
    $db->del("$lang/packages/$package/long");
    $db->del("$lang/packages/$package/data");
    $db->del("$lang/packages/$package/age");
    $db->del("$lang/packages/$package/reviewers");
    $db->del("$lang/packages/$package/timestamp");
    $db->del("$lang/packages/$package/oldshort");
    $db->del("$lang/packages/$package/oldlong");
    $db->del("$lang/packages/$package/iter");
    $db->del("$lang/packages/$package/comment");
    $db->del("$lang/packages/$package/log");
  } else {
    print STDERR "add to db failed ($@)\n";
  }

  DDTSS_Close($db);
}

# Go through the reviewed translations and send them if they've got enough reviews
sub process_reviewed {
  my $db = DDTSS_Open_Read();

  my ($key, $value, $langs);
  my (@todo,@pending);

  $langs = shift;
  if (not defined $langs) {
    $db->get("langs", $langs);
  }

  my @langs = split /,/,$langs;
  
  for my $lang (@langs) {
    my $numreviewers;
    $db->get("$lang/config/numreviewers", $numreviewers);

    ddtss_match( $db, "$lang/packages/", sub {
      my ($key, $value) = @_;
      return unless $key =~ m,^$lang/packages/([\w.+-]+)$,;
      my $package = $1;
      return unless $value =~ /^forreview/;

      if ($numreviewers > 0) {
        my $reviewers;
        if ($db->get("$lang/packages/$package/reviewers",$reviewers) == 0) {
          my @a;             # Dummy for split
          my $timestamp = 0; # timestamp of package
          my $t = 0;         # Time delay bonus
          my $r = scalar( @a=split /,/,$reviewers );  # Number of reviewers
          
          $db->get("$lang/packages/$package/timestamp", $timestamp);
          if ($timestamp > 0) {
            $t = int((time() - $timestamp) / (86400*7)) # number of weeks since last change
          }

          if ($r > 0 and ($r+$t) >= $numreviewers) {
            push @todo, [ $lang, $package ];
          }
        }
      } else {
        push @todo, [$lang, $package];
      }
    }, "^$lang/packages/([\\w.+-]+)\$");
  }

  DDTSS_Close($db);

  # Return if nothing to do
  return if scalar(@todo) == 0;

  for my $p (@todo) {
    my($lang,$package) = @$p;
    submit_one_package($lang,$package);
  }
}

sub DDTSS_Set_Data_For_Package {
  my $db = shift;
  my $lang = shift;
  my $package = shift;
  my $data = shift;

  my ($prio) = ($data =~ /^# Prioritize: (\d+)$/m);
  if (not defined $prio) {
    $prio = 30;
  }

  my $timestamp = time();

  $db->put("$lang/packages/$package/data", $data);
  $db->put("$lang/packages/$package/age", $timestamp);
  $db->put("$lang/packages/$package", "untranslated,$prio");

  DDTSS_Log( $db, "$lang/packages/$package/log", $timestamp." processed from todo");
}

sub DDTSS_Get_commonpackages {
  my $text = shift;
  my @commonpackages = get_commonpackages_by_text($text);
  return @commonpackages;
}

sub DDTSS_Get_User_Layout {
  my $db = shift;
  my $user = shift;

  my $layout;
  $db->get("aliases/$user/layout", $layout);
  if ($layout eq "") {
    $layout = "dynamic";
  }
  return $layout;
}

sub DDTSS_Set_User_Layout {
  my $db = shift;
  my $user = shift;
  my $layout = shift;

  $db->put("aliases/$user/layout", $layout);
}

sub DDTSS_Get_Language_Team_Config {
  my $db = shift;
  my $lang = shift;

  my $minuntranslated;
  my $numreviewers;
  my $requirelogin;
  my $languagedirection;
  $db->get("$lang/config/minuntranslated", $minuntranslated);
  $db->get("$lang/config/numreviewers", $numreviewers);
  $db->get("$lang/config/requirelogin", $requirelogin);
  $db->get("$lang/config/languagedirection", $languagedirection);
  return ($minuntranslated, $numreviewers, $requirelogin, $languagedirection);
}

sub DDTSS_Set_Language_Team_Config {
  my $db = shift;
  my $lang = shift;
  my $minuntranslated = shift;
  my $numreviewers = shift;
  my $requirelogin = shift;
  my $languagedirection = shift;

  $db->put("$lang/config/minuntranslated", $minuntranslated);
  $db->put("$lang/config/numreviewers", $numreviewers);
  $db->put("$lang/config/requirelogin", $requirelogin);
  $db->put("$lang/config/languagedirection", $languagedirection);
}

sub DDTSS_Activate_User {
  my $db = shift;
  my $user = shift;

  $db->put("aliases/$user/active", 1);
}

sub DDTSS_Put_Logs($$$$$) {
    my $db = shift;
    my $lang = shift;
    my $timestamp = shift;
    my $package = shift;
    my $log = shift;
    $log = get_utf8($log);

    my $dbh = $db->{dbh};
    if ($db->{mode} eq "r") {
        warn "readonly transaction";
        return 1;
    }
    my $sth = $dbh->prepare("INSERT INTO completed_translation_logs (timestamp, package, lang, log) VALUES (to_timestamp(?),?,?,?)", {});
    $sth->execute($timestamp, $package, $lang, $log) or die $dbh->errstr;
    return undef;
}

1;

