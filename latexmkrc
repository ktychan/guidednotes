require File::Basename;
require File::Copy;

my $root = Cwd::abs_path(File::Basename::dirname(__FILE__) . '/..');
$ENV{'TEXINPUTS'} = "./:$root/:$root/guidednotes/:" . ($ENV{'TEXINPUTS'} // '');
$ENV{'LUAINPUTS'} = "./.aux/:$root/guidednotes/:" . ($ENV{'LUAINPUTS'} // '');

set_tex_cmds( '--shell-escape --synctex=1 %O %P' );
$pdf_mode = 4;  # 4 is lualatex, 5 is xelatex
$dvi_mode = 0;
$postscript_mode = 0;
$do_cd = 1;
$aux_dir = '.aux';
s/^--?jobname=(final|draft)$/-jobname=%A-$1/ foreach @ARGV;
@ARGV = map { /^--?usepretex=(.*)$/s ? "-pretex=$1" : $_ } grep { !/^--?usepretex$/ } @ARGV;
$pre_tex_code = q{\AddToHook{package/pgfplots/after}{\pgfplotsset{contour lua/.append style={contour external/cmd={local d = os.getenv(\"TEXMF_OUTPUT_DIRECTORY\") local o = io.open if d then io.open = function(f, m) if string.sub(f, 1, 1) == \"/\" then return o(f, m) end return o(d .. \"/\" .. f, m) end end local ok, e = pcall(require, \"\scriptbase\") io.open = o if not ok then error(e) end}}}}};
my $base_pre_tex_code = $pre_tex_code;
my $cli_pre_tex_code;
sub job_variant {
  return undef unless defined $root_filename && defined $tex_basename;
  return $root_filename =~ /^\Q$tex_basename\E-(final|draft)$/ ? $1 : undef;
}

sub final_doc { return (job_variant() // '') eq 'final' ? $tex_basename : undef; }

add_hook('before_xlatex', sub {
  ($cli_pre_tex_code = $pre_tex_code) =~ s/^\Q$base_pre_tex_code\E// if !defined $cli_pre_tex_code;
  $pre_tex_code = $base_pre_tex_code;
  my $variant = job_variant() // '';
  $pre_tex_code .= '\def\GNnotesjob{' . ($variant eq 'final' ? 'main-final' : 'main') . '}';
  $pre_tex_code .= '\PassOptionsToClass{final}{guidednotes}' if $variant eq 'final';
  $pre_tex_code .= '\let\GNdocumentclass\documentclass\RenewDocumentCommand{\documentclass}{o}{\IfValueTF{#1}{\GNdocumentclass[draft,#1]}{\GNdocumentclass[draft]}}' if $variant eq 'draft';
  $pre_tex_code .= $cli_pre_tex_code;
  return 0;
});

$pdf_previewer = "open -a Skim";

$clean_ext = 'nav snm weeks.csv %R_contourtmp*.dat %R_contourtmp*.lua %R_contourtmp*.table';

my @NESTED = ('latexmk', '-silent', '-interaction=nonstopmode', '-halt-on-error');

sub aux_prefix {
  return (defined $aux_dir && $aux_dir ne '' && $aux_dir ne '.') ? "$aux_dir/" : '';
}

sub fls_of {
  my ($base) = @_;
  my ($dir, $name) = $base =~ m{^(.*/)?([^/]+)$};
  return ($dir // '') . aux_prefix() . "$name.fls";
}

sub project_sources {
  my ($base) = @_;
  my ($dir) = $base =~ m{^(.*/)};
  $dir //= '';
  open(my $fh, '<', fls_of($base)) or return ();
  my (%out, @in, %seen, @files);
  while (<$fh>) {
    chomp;
    s{^(INPUT|OUTPUT) \./}{$1 };
    if (/^OUTPUT (.+)$/) { $out{$1} = 1; }
    elsif (/^INPUT (.+)$/) { push @in, $1; }
  }
  close $fh;
  foreach my $f (@in) {
    next if $out{$f} || ($f =~ m{^/} && index($f, "$root/") != 0);
    my $g = $f =~ m{^/} ? $f : $dir . $f;
    push @files, $g unless $seen{$g}++;
  }
  return @files;
}

sub register_sources {
  my ($rulename, $base) = @_;
  my @files = project_sources($base);
  rdb_set_source($rulename, @files) if @files;
}

sub is_figure { return $_[0] =~ m{(?:^|/)standalones/[^/]+$}; }

add_cus_dep('tex', 'pdf', 0, 'standalone_pdf');
sub standalone_pdf {
  my ($base) = @_;
  return 0 unless is_figure($base);
  local $ENV{LATEXMK_NESTED_FIGURE} = 1;
  my $ret = system(@NESTED, "$base.tex");
  register_sources($rule, $base);
  return $ret;
}

add_hook('before_xlatex', sub {
  return 0 if $ENV{LATEXMK_NESTED_FIGURE} || Cwd::getcwd() =~ m{/standalones$};
  my ($sdir) = grep { -d $_ } ('standalones', '../standalones');
  return 0 unless $sdir;
  my @missing;
  foreach my $tex (glob("$sdir/*.tex")) {
    (my $pdf = $tex) =~ s/\.tex$/.pdf/;
    next if -e $pdf;
    open(my $fh, '<', $tex) or next;
    local $/;
    my $body = <$fh>;
    close $fh;
    push @missing, $tex if $body =~ m{^[^%\n]*\\documentclass}m;
  }
  return 0 unless @missing;
  print "Latexmk: building ", scalar(@missing), " missing figure(s) in $sdir\n";
  local $ENV{LATEXMK_NESTED_FIGURE} = 1;
  return system(@NESTED, @missing);
});

add_hook('after_xlatex_analysis', sub {
  foreach my $r (keys %rule_db) {
    register_sources($r, $1) if $r =~ m{^cusdep tex pdf (.+)$} && is_figure($1);
  }
  my ($cfg) = grep { -e $_ } ('config.yml', '../config.yml');
  if ($cfg && grep { m{guidednotes\.cls$} } rdb_get_source($rule)) {
    rdb_ensure_file($rule, $cfg);
  }
  return 0;
});

sub slide_figures {
  open(my $fh, '<', aux_prefix() . "$root_filename.slidefigs") or return ();
  my (%seen, @figs);
  while (<$fh>) {
    chomp;
    push @figs, $_ if $_ ne '' && !$seen{$_}++ && -e "$_.tex";
  }
  close $fh;
  return @figs;
}

sub slide_copy_stale {
  my ($fig) = @_;
  my $pdf = "$fig-slides.pdf";
  return 1 unless -e $pdf;
  my $t = (stat $pdf)[9];
  foreach my $s (project_sources("$fig-slides")) {
    return 1 if !-e $s || (stat $s)[9] > $t;
  }
  return 0;
}

sub make_slide_copy {
  my ($fig) = @_;
  my ($name) = $fig =~ m{([^/]+)$};
  local $ENV{LATEXMK_NESTED_FIGURE} = 1;
  my $ret = system(@NESTED, "-jobname=$name-slides",
    '-pretex=\PassOptionsToPackage{slides}{guidednotes-typography}', "$fig.tex");
  die "Latexmk: figure $fig-slides.pdf failed; $root_filename.tex uses it, so it was not built\n" if $ret;
}

add_hook('before_xlatex', sub {
  return 0 if $ENV{LATEXMK_NESTED_FIGURE};
  foreach my $fig (slide_figures()) {
    make_slide_copy($fig) if slide_copy_stale($fig);
  }
  return 0;
});

add_hook('after_xlatex_analysis', sub {
  return 0 if $ENV{LATEXMK_NESTED_FIGURE};
  foreach my $fig (slide_figures()) {
    my $fresh = !-e "$fig-slides.pdf";
    make_slide_copy($fig) if $fresh;
    rdb_ensure_file($rule, "$fig-slides.pdf", undef, $fresh ? 1 : 0);
    rdb_ensure_file($rule, $_) foreach project_sources("$fig-slides");
  }
  return 0;
});

add_hook('cleanup_extra_full', sub {
  foreach my $fig (slide_figures()) {
    my ($dir, $name) = $fig =~ m{^(.*/)?([^/]+)$};
    $dir //= '';
    unlink grep { -f } map { glob } ("$dir$name-slides.*", $dir . aux_prefix() . "$name-slides.*");
  }
  unlink aux_prefix() . "$root_filename.slidefigs";
  return 0;
});

sub xr_name {
  my ($n) = @_;
  my $ad = aux_prefix();
  $n =~ s{^\./}{};
  $n =~ s{^\Q$ad\E}{} if $ad ne '';
  return $n;
}

sub job_args {
  my ($x) = @_;
  return ("$x.tex") if -e "$x.tex";
  return ("-jobname=$2", "$1.tex") if $x =~ /^(.+)-(final|draft)$/ && -e "$1.tex";
  return ();
}

sub xr_documents {
  my %x;
  foreach my $s (rdb_get_source($rule)) {
    $x{xr_name($1)} = 1 if $s =~ m{^(.+)\.aux$};
  }
  if (open(my $lg, '<', aux_prefix() . "$root_filename.log")) {
    while (<$lg>) { $x{xr_name($1)} = 1 if /No file (\S+)\.aux/; }
    close $lg;
  }
  return grep { $_ ne $root_filename && !m{/} && job_args($_) } keys %x;
}

add_hook('before_xlatex', sub {
  return 0 if $ENV{LATEXMK_NESTED_FIGURE};
  local $ENV{LATEXMK_NESTED_XR} = 1;
  foreach my $x (xr_documents()) {
    my $ret = system(@NESTED, job_args($x));
    die "Latexmk: job $x failed; $root_filename.tex cites its .aux, so it was not built\n" if $ret;
  }
  return 0;
});

add_hook('after_xlatex_analysis', sub {
  return 0 if $ENV{LATEXMK_NESTED_FIGURE};
  local $ENV{LATEXMK_NESTED_XR} = 1;
  my $ad = aux_prefix();
  foreach my $x (xr_documents()) {
    my $fresh = !-e "$ad$x.aux";
    if ($fresh && system(@NESTED, job_args($x))) {
      die "Latexmk: job $x failed; $root_filename.tex cites its .aux, so it was not built\n";
    }
    rdb_ensure_file($rule, "$ad$x.aux", undef, $fresh ? 1 : 0);
    rdb_ensure_file($rule, $_) foreach project_sources($x);
  }
  return 0;
});

sub course_prefix {
  my %c;
  if (open(my $fh, '<', "$root/config.yml")) {
    while (<$fh>) { $c{$1} = $2 if /^(subj|number):\s*(\S+)/; }
    close $fh;
  }
  my $branch = `git rev-parse --abbrev-ref HEAD 2>/dev/null`;
  chomp $branch;
  return join('_', grep { $_ ne '' } ($c{subj} // '', $c{number} // '', $branch));
}

sub week_rows {
  open(my $fh, '<', aux_prefix() . "$root_filename.weeks.csv") or return ();
  <$fh>;
  my @rows;
  while (<$fh>) { chomp; push @rows, [split /,/]; }
  close $fh;
  return @rows;
}

sub weeks_stale {
  my $pdf = "$root_filename.pdf";
  return 0 unless -e $pdf;
  my $pdf_time = (stat $pdf)[9];
  my $prefix = course_prefix();
  foreach my $r (week_rows()) {
    my ($week, $from, $to) = @$r;
    next if $from > $to;
    my $out = "build/${prefix}_week$week.pdf";
    return 1 if !-e $out || (stat $out)[9] < $pdf_time;
  }
  return 0;
}

sub split_weeks {
  my $prefix = course_prefix();
  mkdir 'build';
  my $n = 0;
  foreach my $r (week_rows()) {
    my ($week, $from, $to) = @$r;
    my $out = "build/${prefix}_week$week.pdf";
    if ($from > $to) { unlink $out; next; }
    my $ret = system('qpdf', "$root_filename.pdf", '--pages', '.', "$from-$to", '--', $out);
    if ($ret) { warn "Latexmk: qpdf failed for week $week (is qpdf installed?)\n"; return 1; }
    $n++;
  }
  print "Latexmk: split $root_filename.pdf into $n week(s) in build/\n";
  return 0;
}

sub copy_name { return course_prefix() . "_$_[0].pdf"; }

sub copy_pdf {
  my ($doc) = @_;
  my $to = copy_name($doc);
  my $from = "$root_filename.pdf";
  return 0 unless -e $from;
  return 0 if -e $to && (stat $to)[9] >= (stat $from)[9];
  if (!File::Copy::copy($from, $to)) { warn "Latexmk: cannot copy $from to $to: $!\n"; return 1; }
  print "Latexmk: copied $from to $to\n";
  return 0;
}

$success_cmd = 'internal final_outputs';
sub final_outputs {
  my $doc = final_doc();
  return 0 if !defined $doc || $ENV{LATEXMK_NESTED_XR};
  my $ret = (weeks_stale() && split_weeks()) || copy_pdf($doc);
  if ($ret) {
    $failure = 1;
    $failure_msg = "could not write the week files or the copy of $root_filename.pdf";
  }
  return $ret;
}

add_hook('cleanup_extra_full', sub {
  my $doc = final_doc();
  return 0 unless defined $doc;
  unlink copy_name($doc);
  my $prefix = course_prefix();
  unlink "build/${prefix}_week$_->[0].pdf" foreach week_rows();
  rmdir 'build';
  return 0;
});

1;
