#!/bin/bash
# 배포할 폴더에 이 Mac이나 사용자를 알 수 있는 값이 남았는지 검사한다. 하나라도 있으면 실패한다.
# 찾을 값은 이 Mac에서 그때그때 읽고, 화면에는 값 대신 종류와 파일만 낸다.
#   bash tools/personal/check_privacy.sh <폴더>
set -euo pipefail

TARGET="${1:?검사할 폴더를 넣어 주세요}"
[ -d "$TARGET" ] || {
  echo "오류: 폴더가 없습니다: $TARGET" >&2
  exit 1
}

# 이 Mac에 있는 Apple 개발용 인증서의 이메일, 이름, 팀 ID
certificate_values() {
  local kind pem subject
  for kind in "Apple Development" "Developer ID Application" "Apple Distribution"; do
    security find-certificate -a -p -c "$kind" 2>/dev/null | awk -v RS='-----END CERTIFICATE-----\n' 'NF {print $0 "-----END CERTIFICATE-----" "\001"}' \
      | while IFS= read -r -d $'\001' pem; do
        subject="$(printf '%s\n' "$pem" | openssl x509 -noout -subject -nameopt utf8,sep_multiline 2>/dev/null)" || continue
        printf '%s\n' "$subject" | sed -n 's/^ *O=/인증서의 이름	/p; s/^ *OU=/인증서의 팀 ID	/p'
        printf '%s\n' "$subject" | grep -oE '[A-Za-z0-9.+_-]+@[A-Za-z0-9.-]+' | sed 's/^/이메일	/' || true
      done
  done
}

private_values() {
  printf '사용자 경로\t%s\n' "/Users/"
  printf '사용자 이름\t%s\n' "$(id -un)" "$(id -F)"
  printf '컴퓨터 이름\t%s\n' "$(scutil --get ComputerName || true)" "$(scutil --get LocalHostName || true)"
  printf '이메일\t%s\n' "$(git config --global user.email || true)"
  certificate_values
}

# UTF-8, UTF-16LE, UTF-16BE로 저장된 값을 모두 찾는다. 대소문자는 가리지 않는다.
VALUES="$(private_values | sort -u)"
cd "$TARGET"
printf '%s\n' "$VALUES" | perl -MEncode -MFile::Find -e '
  my @words;
  while (<STDIN>) {
    chomp;
    my ($kind, $value) = split /\t/, $_, 2;
    next if !defined $value || length($value) < 4;
    my $text = decode("UTF-8", $value);
    push @words, [$kind, map { lc encode($_, $text) } "UTF-8", "UTF-16LE", "UTF-16BE"];
  }
  die "오류: 찾을 값을 읽지 못했습니다.\n" if @words < 5;
  my ($found, $files) = (0, 0);
  find({no_chdir => 1, wanted => sub {
    my $path = $_;
    my $data = $path;
    if (-l $path) { $data .= readlink $path }
    elsif (-f $path) {
      open my $file, "<:raw", $path or die "오류: 읽지 못했습니다: $path\n";
      local $/;
      $data = <$file> // "";
      $files++;
    } else { return }
    $data = lc $data;
    my %seen;
    for my $word (@words) {
      my ($kind, @forms) = @$word;
      next if $seen{$kind} || !grep { index($data, $_) >= 0 } @forms;
      $seen{$kind} = 1;
      $found++;
      print STDERR "남아 있음: $kind - $path\n";
    }
  }}, ".");
  die "오류: 검사할 파일이 없습니다.\n" if !$files;
  die "오류: 개인정보가 남아 있습니다.\n" if $found;
  print "개인정보 검사를 통과했습니다(파일 $files개, 찾은 값 0개).\n";
'
