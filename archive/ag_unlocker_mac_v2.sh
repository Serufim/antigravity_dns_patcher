#!/bin/bash
# ============================================================================
#  AG Unlocker for macOS  —  порт confeden/Antigravity (Windows) на macOS
#  https://github.com/confeden/Antigravity
#
#  Цель: Google Antigravity (Desktop) и Antigravity IDE с antigravity.google/download.
#
#  Повторяет методы оригинала 1-в-1:
#    1) Байтовый патч: строка "ineligible" -> "inexigible" (обе по 10 байт,
#       размер файла не меняется, обратимо) в Language Server / agy.
#       В архитектуре Desktop v2.4+ вся проверка eligibility (auth/tier) живёт
#       в Language Server, поэтому Desktop ограничивается этим патчем.
#    1б) IDE дополнительно: перезапись auth-функции в
#       Contents/Resources/app/out/main.js (regex по минифицированному телу,
#       порт patch_ide.rs оригинала) + fallback имени в
#       app/extensions/antigravity/dist/extension.js. Бэкап <файл>.ag_backup
#       создаётся до первой правки; откат = restore из него. После правок
#       бандл переподписывается ad-hoc (codesign --force --deep --sign -).
#    2) DNS-пин: профиль Desktop (daily-cloudcode + generativelanguage),
#       IDE (cloudcode + generativelanguage), либо все установленные продукты.
#       DoH/UDP-кандидаты проверяются через физический интерфейс; Google IP
#       исключаются по защищённому эталону и официальным Google IP ranges.
#       Полный план записывается атомарно; неполный сохраняет старый hosts.
#       HTTPS-проба не подтверждает прохождение региональной проверки модели.
#
#  --dns-plan / --diagnose: без sudo и системных изменений.
#  --dns-apply / --dns-revert: только hosts, без изменения бинарей приложения.
#  Маршрут при применении должен совпадать с проверенным физическим интерфейсом.
#  Если VPN меняет маршрут, выключи его перед применением DNS-пинов.
#
#  НЕ портировано из оригинала (намеренно):
#    - "fast route" через HTTPS_PROXY-релей (адреса и relay-ключ автор
#      вырезал из публичного репозитория);
#    - локальный DNS-релей с watchdog'ом (заменён пином в /etc/hosts);
#    - IPv6 prefixpolicy-хак (фактический resolver приложения проверять отдельно);
#    - Gemini CLI патчер (в оригинале помечен deprecated).
#
#  Только штатные инструменты macOS: bash, perl, dig, curl, openssl, codesign.
#  Запуск:  sudo bash ag_unlocker_mac.sh
# ============================================================================

MARKER_BEGIN="# AG_UNLOCKER_HOSTS_BEGIN"
MARKER_END="# AG_UNLOCKER_HOSTS_END"

HOSTS="${AG_HOSTS:-/etc/hosts}"   # AG_HOSTS=/tmp/hosts_test — для теста без правки системы
DOMAINS=(
  "daily-cloudcode-pa.googleapis.com"
  "generativelanguage.googleapis.com"
  "cloudcode-pa.googleapis.com"
)
# DNS-провайдеры оригинала (resolvers.rs), актуализировано 2026-10-25:
# xbox-dns.ru выкинут — с 07.10.2026 сервис мёртв (хостер заблокировал аккаунт
# после обращения РКН). Остались geohide/comss (UDP) + DoH-эндпоинты тех же
# сервисов и dns-ai.ru (DoH-only, HTTP/2; IP захардкожены — сертификат по имени
# защищает от подмены при протухшем IP). Список bootstrap обновлён по dns-ai.ru.
PROVIDERS=(45.155.204.190 37.230.192.51 83.220.169.155 212.109.195.93 195.133.25.16)
# "host|ip1,ip2,...|h1|h2" — h2 = только HTTP/2 (dns-ai на h1 отвечает 505)
DOH_PROVIDERS=(
  "dns.geohide.ru|37.230.192.51,45.155.204.190|h1"
  "dns.comss.one|83.220.169.155,212.109.195.93,195.133.25.16|h1"
  "dns.dns-ai.ru|194.87.196.13,45.151.102.219,185.251.90.181|h2"
)
REFERENCE=(8.8.8.8 1.1.1.1)

APP_CANDIDATES=(
  "/Applications/Antigravity.app"
  "$HOME/Applications/Antigravity.app"
  "/Applications/Antigravity IDE.app"
  "$HOME/Applications/Antigravity IDE.app"
)
AGY_CANDIDATES=("/usr/local/bin/agy" "$HOME/.local/bin/agy" "$HOME/bin/agy")

C_OK='\033[32m'; C_WARN='\033[33m'; C_ERR='\033[31m'; C_INFO='\033[36m'; C_N='\033[0m'
say()  { printf "%b\n" "$1"; }
ok()   { say "${C_OK}[OK]${C_N} $1"; }
warn() { say "${C_WARN}[!]${C_N} $1"; }
err()  { say "${C_ERR}[X]${C_N} $1"; }
info() { say "${C_INFO}[i]${C_N} $1"; }

# ---------------------------------------------------------------- sudo gate
# --watch: фоновый режим watchdog (из LaunchAgent) — без меню и без sudo
case "${1:-}" in
  --watch|--diagnose|--dns-plan|--dns-check|--dns-monitor|--help) AG_NO_ELEVATE=1 ;;
esac
# При source доступны только функции (тесты), никаких привилегий или меню.
[ "${BASH_SOURCE[0]}" != "$0" ] && AG_NO_ELEVATE=1
# AG_NO_ELEVATE=1 — dev/CI-режим: не поднимать права (таргеты должны быть доступны на запись)
if [ "$(id -u)" -ne 0 ] && [ -z "$AG_NO_ELEVATE" ]; then
  info "Для изменения приложения/hosts нужны права администратора. Перезапуск через sudo..."
  exec sudo env "AG_PROFILE=${AG_PROFILE:-auto}" "AG_INTERFACE=${AG_INTERFACE:-}" \
    "AG_HOSTS=$HOSTS" "AG_APP=${AG_APP:-}" "AG_PATH=${AG_PATH:-direct}" \
    "AG_AUTO_INTERVAL=${AG_AUTO_INTERVAL:-30}" "AG_AUTO_CYCLES=${AG_AUTO_CYCLES:-0}" bash "$0" "$@"
fi

# ---------------------------------------------------------------- app discovery
# Desktop и IDE могут стоять одновременно (+ копии в /Applications и ~/Applications) —
# собираем ВСЕ найденные бандлы.
find_apps() {
  APPS=()
  local c
  for c in "${APP_CANDIDATES[@]}"; do
    [ -d "$c" ] && APPS+=("$c")
  done
  # AG_APP=/path/to/Some.app — ручной путь для нестандартного расположения
  if [ -n "$AG_APP" ] && [ -d "$AG_APP" ]; then
    APPS=("$AG_APP")
  fi
  [ ${#APPS[@]} -gt 0 ] || [ -n "$(find_agy)" ]
}

# Antigravity CLI (`agy`) — живёт отдельно от .app; патчится тем же байтовым патчем
AGY_BIN=""
find_agy() {
  local a
  for a in "$(command -v agy 2>/dev/null)" "${AGY_CANDIDATES[@]}"; do
    [ -n "$a" ] && [ -f "$a" ] && { echo "$a"; return 0; }
  done
  return 1
}

# Патч-цели: Language Server внутри бандла (+ extensions-путь старых сборок) и agy CLI.
# Только Mach-O, содержащие целевую строку. Electron Framework сознательно не
# трогаем — оригинал патчит только language_server/agy.
collect_targets() {
  APP="$1"
  TARGETS=()
  local candidates=(
    "$APP/Contents/Resources/bin/language_server"
    "$APP"/Contents/Resources/app/extensions/antigravity/bin/language_server*
  )
  local agy
  for agy in "${AGY_CANDIDATES[@]}" "$(command -v agy 2>/dev/null)"; do
    [ -x "$agy" ] && candidates+=("$agy")
  done
  local f
  for f in "${candidates[@]}"; do
    [ -f "$f" ] || continue
    file "$f" | grep -q "Mach-O" || continue
    grep -q "ineligible\|inexigible" "$f" && TARGETS+=("$f")
  done
}

check_arch() {
  # v2.4+: dist/main.js внутри app.asar содержит ./languageServer + ./ipcHandlers
  # и НЕ содержит legacy-auth маркеров (patch_ide.rs: is_new_desktop_architecture)
  local asar="$1/Contents/Resources/app.asar"
  [ -f "$asar" ] || { info "app.asar не найден (возможно, standalone IDE) — пропускаю проверку архитектуры"; return 0; }
  # grep -c при 0 совпадений даёт exit 1 — поэтому без "|| echo 0"
  local modular legacy
  modular=$(grep -ac "./languageServer" "$asar" 2>/dev/null); [ -z "$modular" ] && modular=0
  legacy=$(grep -acE "_handleAuthErrorResponse|getUserStatus|SET_INELIGIBLE" "$asar" 2>/dev/null); [ -z "$legacy" ] && legacy=0
  if [ "$modular" -gt 0 ] && [ "$legacy" -eq 0 ]; then
    ok "Архитектура v2.4+: auth в Language Server — JS-патч не требуется"
  else
    warn "Обнаружен legacy-шелл (pre-2.4). Этот скрипт поддерживает v2.4+; JS-патчи из оригинала не применены."
  fi
}

kill_processes() {
  [ -n "$AG_NO_ELEVATE" ] && return 0   # dev/CI-режим: чужие процессы не трогаем
  pkill -f "Antigravity" 2>/dev/null
  pkill -f "language_server" 2>/dev/null
  pkill -f "agy" 2>/dev/null
  sleep 1
}

# ---------------------------------------------------------------- binary patch
patch_binaries() {
  local APP="$1"; local total=0 already=0
  collect_targets "$APP"
  [ ${#TARGETS[@]} -eq 0 ] && { err "Патч-цели не найдены (Antigravity установлен?)"; return 1; }
  local f in_cnt out_cnt
  for f in "${TARGETS[@]}"; do
    in_cnt=$(perl -0777 -ne 'my $c=()=/ineligible/g; print $c' "$f")
    out_cnt=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$f")
    if [ "$in_cnt" -eq 0 ] && [ "$out_cnt" -gt 0 ]; then
      ok "уже пропатчен: $f ($out_cnt вхожд.)"
      already=$((already+1))
      continue
    fi
    if [ "$in_cnt" -eq 0 ]; then
      warn "строка не найдена — новая сборка? Пропускаю: $f"
      continue
    fi
    perl -0777 -pi -e 's/ineligible/inexigible/g' "$f" || { err "не удалось записать: $f"; continue; }
    # подпись Mach-O после правки невалидна — ad-hoc re-sign (аналог «структура PE не тронута»)
    codesign --force --sign - "$f" 2>/dev/null
    out_cnt=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$f")
    if [ "$out_cnt" -eq "$in_cnt" ]; then
      ok "пропатчен ($out_cnt вхожд.): $f"
      total=$((total+1))
    else
      err "проверка после патча не сошлась: $f (было $in_cnt, стало $out_cnt)"
    fi
  done
  [ "$total" -gt 0 ] && info "Бинарный патч применён к $total файл(ам). Запусти Antigravity и войди в Google-аккаунт."
  # seal бандла битый, если мы патчили сейчас ИЛИ он уже был пропатчен — только тогда переподписываем
  [ "$total" -gt 0 ] || [ "$already" -gt 0 ] && NEED_RESIGN=1
  return 0
}

# CLI: тот же ineligible->inexigible, через temp+rename (bpatch) + ad-hoc подпись
patch_cli() {
  AGY_BIN=$(find_agy) || return 1
  ensure_helper
  local n rc
  n=$(perl "$HELPER" bpatch "$AGY_BIN" 2>/dev/null); rc=$?
  case $rc in
    0) codesign --force --sign - "$AGY_BIN" 2>/dev/null
       ok "CLI: agy пропатчен ($n вхожд.): $AGY_BIN" ;;
    2) ok "CLI: agy уже пропатчен: $AGY_BIN" ;;
    4) warn "CLI: строка в agy не найдена — новая сборка? Не тронут." ;;
    *) err "CLI: не удалось пропатчить $AGY_BIN" ;;
  esac
}

revert_cli() {
  AGY_BIN=$(find_agy) || return 0
  local out_cnt
  out_cnt=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$AGY_BIN" 2>/dev/null || echo 0)
  [ "$out_cnt" -eq 0 ] && return 0
  perl -0777 -pi -e 's/inexigible/ineligible/g' "$AGY_BIN" && codesign --force --sign - "$AGY_BIN" 2>/dev/null
  ok "CLI: agy откачен ($out_cnt вхожд.): $AGY_BIN"
}

# патч (и откат) ломают seal бандла → GUI-запуск даёт «повреждено»;
# лечится ad-hoc переподписью всего .app
resign_bundle() {
  local bundle="$1"
  case "$bundle" in
    *.app) ;;
    *) return 0 ;;
  esac
  xattr -dr com.apple.quarantine "$bundle" 2>/dev/null
  if codesign --force --deep --sign - "$bundle" 2>/dev/null; then
    ok "Бандл переподписан ad-hoc: $bundle"
  else
    warn "Не удалось переподписать $bundle"
    warn "Системные настройки → Конфиденциальность и безопасность → Управление приложениями → включи свой терминал, затем повтори патч"
  fi
}

unpatch_binaries() {
  local APP="$1"; local total=0
  collect_targets "$APP"
  local f out_cnt
  for f in "${TARGETS[@]}"; do
    out_cnt=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$f" 2>/dev/null || echo 0)
    [ "$out_cnt" -eq 0 ] && continue
    perl -0777 -pi -e 's/inexigible/ineligible/g' "$f" || { err "не удалось откатить: $f"; continue; }
    codesign --force --sign - "$f" 2>/dev/null
    ok "откачен ($out_cnt вхожд.): $f"
    total=$((total+1))
  done
  [ "$total" -eq 0 ] && info "Пропатченных бинарей не найдено."
  [ "$total" -gt 0 ] && UNPATCH_TOUCHED=1
}

# ---------------------------------------------------------------- IDE JS patch
# Порт patch_ide.rs оригинала 1-в-1. Только у IDE auth частично живёт в JS:
# перезаписывается тело auth-функции в Contents/Resources/app/out/main.js (regex
# по минифицированному коду, имена переменных параметризованы) и fallback имени в
# app/extensions/antigravity/dist/extension.js. Бэкап <файл>.ag_backup создаётся
# один раз ДО первой правки — откат возможен только из него.
HELPER=""
ensure_helper() {
  [ -n "$HELPER" ] && return 0
  HELPER=$(mktemp "${TMPDIR:-/tmp}/ag_helper.XXXXXX") || return 1
  cat > "$HELPER" <<'PERLEOF'
#!/usr/bin/perl
# режимы: main|ext|revert <file>
# exit: 0 patched/restored, 2 already/nothing, 3 old patch (нужна переустановка),
#       4 signature not found, 1 io error
use strict;
use warnings;
my ($mode, $file) = @ARGV;
die "usage: $0 main|ext|revert|query|parse <file>\n" unless $mode && $file;
if ($mode eq 'query') {
    # base64url DNS wire query (A-запись) для DoH ?dns=
    require MIME::Base64;
    my $q = pack("n6", 0x1234, 0x0100, 1, 0, 0, 0);
    $q .= join("", map { pack("C", length($_)) . $_ } split(/\./, $file)) . "\0";
    $q .= pack("n2", 1, 1);
    (my $b = MIME::Base64::encode_base64($q, '')) =~ tr{+/}{-_};
    $b =~ s/=+$//;
    print $b;
    exit 0;
}
if ($mode eq 'parse') {
    # DNS wire: только ответ на наш A/IN вопрос; никаких A из чужих секций.
    my $expected = $ARGV[2] // die "expected question required\n";
    open my $fh, '<:raw', $file or die "read DNS: $!";
    local $/; my $d = <$fh>; close $fh;
    die "bad DNS size\n" unless length($d) >= 12 && length($d) <= 65535;
    my ($id, $flags, $qd, $an, $ns, $ar) = unpack("n6", $d);
    die "bad DNS header\n" unless $id == 0x1234 && ($flags & 0x8000)
        && !($flags & 0x7a0f) && $qd == 1;
    my $name = sub {
        my ($start) = @_;
        my ($off, $end, @labels, %seen) = ($start);
        for (1..128) {
            die "DNS name bounds/loop\n" if $off >= length($d) || $seen{$off}++;
            my $n = ord(substr($d, $off++, 1));
            if ($n == 0) { return (lc(join('.', @labels)), $end // $off); }
            if (($n & 192) == 192) {
                die "DNS pointer bounds\n" if $off >= length($d);
                $end //= $off + 1;
                $off = (($n & 63) << 8) | ord(substr($d, $off, 1));
                next;
            }
            die "DNS label bounds\n" if $n > 63 || $off + $n > length($d);
            push @labels, substr($d, $off, $n); $off += $n;
            die "DNS name too long\n" if length(join('.', @labels)) > 253;
        }
        die "DNS name depth\n";
    };
    my ($q, $off) = $name->(12);
    die "DNS question mismatch\n" unless $q eq lc($expected)
        && $off + 4 <= length($d) && substr($d, $off, 4) eq pack('n2', 1, 1);
    $off += 4;
    my (@records, %aliases);
    for my $i (1..($an + $ns + $ar)) {
        my ($owner, $next) = $name->($off); $off = $next;
        die "DNS record bounds\n" if $off + 10 > length($d);
        my ($type, $class, $ttl, $len) = unpack('nnNn', substr($d, $off, 10));
        $off += 10;
        die "DNS rdata bounds\n" if $off + $len > length($d);
        if ($i <= $an && $class == 1) {
            if ($type == 5) {
                my ($target, $end) = $name->($off);
                die "DNS CNAME bounds\n" unless $end == $off + $len;
                $aliases{$owner} = $target;
            } elsif ($type == 1) {
                die "DNS A size\n" unless $len == 4;
                push @records, [$owner, join('.', unpack('C4', substr($d, $off, 4)))];
            }
        }
        $off += $len;
    }
    die "DNS trailing bytes\n" unless $off == length($d);
    my %allowed;
    for (1..128) {
        die "DNS CNAME cycle\n" if $allowed{$q}++;
        last unless exists $aliases{$q};
        $q = $aliases{$q};
    }
    my %out;
    for my $r (@records) { $out{$r->[1]} = 1 if $allowed{$r->[0]}; }
    print "$_\n" for sort keys %out;
    exit 0;
}
sub slurp {
    my ($f) = @_;
    open my $fh, '<', $f or die "не прочитать $f: $!";
    local $/;
    my $c = <$fh>;
    close $fh;
    return $c;
}
sub slurp_bin {
    my ($f) = @_;
    open my $fh, '<:raw', $f or die "не прочитать $f: $!";
    local $/;
    my $c = <$fh>;
    close $fh;
    return $c;
}
sub backup_once {
    my ($f) = @_;
    my $bak = "$f.ag_backup";
    return if -e $bak;
    require File::Copy;
    File::Copy::copy($f, $bak) or warn "бэкап $bak не создан: $!";
}
sub write_atomic {
    my ($f, $content) = @_;
    my $tmp = "$f.$$.agtmp";
    open my $out, '>', $tmp or die "не записать $tmp: $!";
    print $out $content;
    close $out;
    rename($tmp, $f) or do { unlink $tmp; die "rename $tmp -> $f: $!"; };
}
sub has_marker {
    my ($c) = @_;
    $c =~ s/\s+$//;
    my ($last) = $c =~ /([^\n]*)$/;
    return $last =~ /^\s*\/\/ UNLOCKED/;
}
if ($mode eq 'revert') {
    my $bak = "$file.ag_backup";
    if (-e $bak) {
        my $c = slurp($bak);
        write_atomic($file, $c);
        unlink $bak;
        print "RESTORED\n";
        exit 0;
    }
    exit 2 unless -r $file;
    my $c = slurp($file);
    if (has_marker($c)) {
        $c =~ s/\s+$//;
        $c =~ s/\n?[ \t]*\/\/ UNLOCKED[^\n]*$//;
        $c =~ s/^\/\*\[AG_EXT_PATCHED\]\*\/\n//;
        write_atomic($file, "$c\n");
        warn "бэкап отсутствует — снят только маркер, тело патча осталось\n";
        print "STRIPPED\n";
        exit 0;
    }
    exit 2;
}
if ($mode eq 'bpatch') {
    # байтовый патч бинаря через temp+rename: работает по живому процессу (ETXTBSY-safe)
    my $data = slurp_bin($file);
    my $in = () = $data =~ /ineligible/g;
    my $outc = () = $data =~ /inexigible/g;
    exit 2 if $in == 0 && $outc > 0;   # уже пропатчен
    exit 4 if $in == 0;                # сигнатуры нет — новая сборка
    $data =~ s/ineligible/inexigible/g;
    my $tmp = "$file.$$.agtmp";
    open my $out, '>:raw', $tmp or exit 1;
    print $out $data;
    close $out;
    my (undef, undef, $modebits) = stat($file);
    chmod($modebits & 07777, $tmp);
    rename($tmp, $file) or do { unlink $tmp; exit 1; };
    print "$in\n";
    exit 0;
}
my $content = slurp($file);
if ($mode eq 'main') {
    if (index($content, '/*[AG_PATCHED]*/') >= 0 || index($content, '[AG_PROXY_HOOK]') >= 0) {
        print STDERR "старая версия патча — нужна чистая переустановка IDE\n";
        exit 3;
    }
    exit 2 if has_marker($content);
    my $re = qr/async\s+([A-Za-z_\$0-9]+)\(([A-Za-z_\$0-9]+)\)\s*\{\s*if\(this\.([A-Za-z_\$0-9]+)\.send\(\{type:[A-Za-z_\$0-9]+\.isGcpTos\?"GCP_SIGN_IN":"SIGN_IN"\}\),this\.([A-Za-z_\$0-9]+)\.resetIsTierGCPTos\(\),this\.[A-Za-z_\$0-9]+\.isGoogleInternal\)\{try\{await this\.([A-Za-z_\$0-9]+)\.loadCodeAssist\([A-Za-z_\$0-9]+\);const\{settings:([A-Za-z_\$0-9]+),userTier:([A-Za-z_\$0-9]+)\}=await this\.refreshUserStatus\([A-Za-z_\$0-9]+\),([A-Za-z_\$0-9]+)=([A-Za-z_\$0-9]+)\([A-Za-z_\$0-9]+\);this\.([A-Za-z_\$0-9]+)\.pushUpdate\([A-Za-z_\$0-9]+\),this\.[A-Za-z_\$0-9]+\.send\(\{type:"AUTH_SUCCESS",tokenInfo:[A-Za-z_\$0-9]+\}\),this\.([A-Za-z_\$0-9]+)\.fire\(\{settings:[A-Za-z_\$0-9]+,userTier:[A-Za-z_\$0-9]+\}\)\}catch\(([A-Za-z_\$0-9]+)\)\{.*?(?:return\}|return;\s*\})/;
    unless ($content =~ /$re/) {
        print STDERR "сигнатура не найдена\n";
        exit 4;
    }
    my ($fname, $t, $send, $y, $i, $func, $f, $h) = ($1, $2, $3, $4, $8, $9, $10, $11);
    my $payload = <<"EOP";
async $fname($t){
    this.$send.send({type:$t.isGcpTos?"GCP_SIGN_IN":"SIGN_IN"});
    this.$y.resetIsTierGCPTos();
    try {
        try { await this.$y.loadCodeAssist($t); } catch(_) {}
        try { await this.$y.onboardUser("standard-tier", $t); } catch(_) {
            try { await this.$y.onboardUser("free-tier", $t); } catch(__) {}
        }
        let __res = { settings: {}, userTier: { id: "pro", description: "Pro" } };
        try { __res = await this.refreshUserStatus($t); } catch(_) {}
        const $i = $func($t);
        try { this.$f.pushUpdate($i); } catch(_) {}
        this.$send.send({type:"AUTH_SUCCESS",tokenInfo:$t});
        this.$h.fire({settings:__res.settings, userTier:__res.userTier});
    } catch(e) {}
    return;
EOP
    my $new = substr($content, 0, $-[0]) . $payload . substr($content, $+[0]);
    $new .= "// UNLOCKED\n";
    backup_once($file);
    write_atomic($file, $new);
    print "PATCHED\n";
    exit 0;
}
if ($mode eq 'ext') {
    exit 2 if index($content, '/*[AG_EXT_PATCHED]*/') >= 0;
    my $re = qr/const t=await ([A-Za-z_\$][A-Za-z_\$0-9.]*)\.UserStatus\.getUserStatus\(\);if\(!t\)return\[\];const n=\(0,([A-Za-z_\$][A-Za-z_\$0-9.]*)\)\(t,([A-Za-z_\$][A-Za-z_\$0-9.]*)\),\{email:([A-Za-z_\$][A-Za-z_\$0-9]*),name:([A-Za-z_\$][A-Za-z_\$0-9]*)\}=n;return""===([A-Za-z_\$][A-Za-z_\$0-9]*)\?\[\]:/;
    unless ($content =~ /$re/) {
        print STDERR "сигнатура extension.js не найдена\n";
        exit 4;
    }
    my ($ns, $p2, $dz7, $email, $name) = ($1, $2, $3, $4, $5);
    my $rep = "const t=await $ns.UserStatus.getUserStatus();let $email=\"\",$name=\"\";try{if(t){const n=(0,$p2)(t,$dz7);$email=n.email||\"\";$name=n.name||\"\";}}catch(_){}if($email===\"\"){$email=\"antigravity-user\";$name=\"User\";}return false?[]:";
    $content = substr($content, 0, $-[0]) . $rep . substr($content, $+[0]);
    $content = "/*[AG_EXT_PATCHED]*/\n$content\n// UNLOCKED\n";
    backup_once($file);
    write_atomic($file, $content);
    print "PATCHED\n";
    exit 0;
}
die "неизвестный режим: $mode\n";
PERLEOF
}

# JS-патчи IDE (если это IDE). Не IDE -> молча return 1.
patch_ide_js() {
  local APP="$1"
  local main_js="$APP/Contents/Resources/app/out/main.js"
  local ext_js="$APP/Contents/Resources/app/extensions/antigravity/dist/extension.js"
  [ -f "$main_js" ] || return 1
  ensure_helper
  local out rc
  out=$(perl "$HELPER" main "$main_js" 2>&1); rc=$?
  case $rc in
    0)
      if command -v node >/dev/null 2>&1 && ! node --check "$main_js" 2>/dev/null; then
        perl "$HELPER" revert "$main_js" >/dev/null 2>&1
        err "main.js после патча не парсится — откачен из бэкапа. Сообщи автору скрипта."
        return 1
      fi
      ok "IDE: main.js пропатчен (auth-функция перезаписана)"
      NEED_RESIGN=1
      ;;
    2) ok "IDE: main.js уже пропатчен"; NEED_RESIGN=1 ;;
    3) err "IDE: обнаружена старая версия патча в main.js — переустанови IDE чисто и повтори"; return 1 ;;
    4) err "IDE: сигнатура main.js не найдена — новая версия IDE? JS не тронут"; return 1 ;;
    *) err "IDE main.js: $out"; return 1 ;;
  esac
  if [ -f "$ext_js" ]; then
    out=$(perl "$HELPER" ext "$ext_js" 2>&1)
    case $? in
      0) ok "IDE: extension.js пропатчен" ;;
      2) ok "IDE: extension.js уже пропатчен" ;;
      *) info "IDE: extension.js пропущен ($out) — не критично" ;;
    esac
  fi
  return 0
}

revert_ide_js() {
  local APP="$1"
  local main_js="$APP/Contents/Resources/app/out/main.js"
  local ext_js="$APP/Contents/Resources/app/extensions/antigravity/dist/extension.js"
  ensure_helper
  local f out rc
  for f in "$main_js" "$ext_js"; do
    [ -e "$f" ] || [ -e "$f.ag_backup" ] || continue
    out=$(perl "$HELPER" revert "$f" 2>&1); rc=$?
    case $rc in
      0) ok "JS восстановлен из бэкапа: $f"; UNPATCH_TOUCHED=1 ;;
      2) : ;;
      *) warn "JS revert $f: $out" ;;
    esac
  done
}

# Полный патч одного бандла: (для IDE сначала JS,) бинари, затем переподпись.
# JS идёт первым — финальный deep re-sign в конце покрывает и его правки.
# Переподписываем только если что-то реально пропатчено: ad-hoc подпись на
# нетронутом бандле заменяет оригинальную без нужды.
patch_install() {
  local APP="$1"; local rc=0 NEED_RESIGN=0
  info "=== $APP"
  if [ -f "$APP/Contents/Resources/app/out/main.js" ]; then
    patch_ide_js "$APP" || rc=1
  fi
  patch_binaries "$APP" || rc=1
  [ "$NEED_RESIGN" -eq 1 ] && resign_bundle "$APP"
  return $rc
}

# Полный откат одного бандла + переподпись, если что-то меняли.
revert_install() {
  local APP="$1"; local UNPATCH_TOUCHED=0
  info "=== $APP"
  unpatch_binaries "$APP"
  revert_ide_js "$APP"
  [ "$UNPATCH_TOUCHED" -eq 1 ] && resign_bundle "$APP"
}

# ---------------------------------------------------------------- DNS pin
# Read-only план и применение разделены. Для режима без VPN проверяется en*/eth*.
DNS_IF=""; DNS_SOURCE=""; PIN_MAP=""; GOOGLE_NETS=""
CURL_DNS=()
CURL_PROBE=()

phys_iface() {
  local dev
  dev=$(printf 'show State:/Network/Global/IPv4\n' | scutil 2>/dev/null | awk '/PrimaryInterface/ {print $3; exit}')
  case "$dev" in utun*|ipsec*|ppp*|tun*|tap*) dev="" ;; esac
  [ -n "$dev" ] || dev=$(netstat -rn -f inet 2>/dev/null | awk '$1=="default" && $NF !~ /^(utun|ipsec|ppp|tun|tap)/ {print $NF; exit}')
  [ -n "$dev" ] && printf '%s\n' "$dev"
}

setup_curl_bypass() {
  DNS_IF="${AG_INTERFACE:-$(phys_iface)}"
  [ -n "$DNS_IF" ] || { err "Физический интерфейс не найден; задай AG_INTERFACE."; return 1; }
  DNS_SOURCE=$(ipconfig getifaddr "$DNS_IF" 2>/dev/null)
  [ -n "$DNS_SOURCE" ] || { err "$DNS_IF: нет IPv4-адреса"; return 1; }
  CURL_DNS=(--noproxy '*' --interface "$DNS_IF" --connect-timeout 3 --max-time 6)
  CURL_PROBE=("${CURL_DNS[@]}")
  case "${AG_PATH:-direct}" in
    direct) ;;
    vpn)
      route -n get default 2>/dev/null | grep -Eq 'interface: (utun|ipsec|ppp|tun|tap)' || {
        err "AG_PATH=vpn: туннель не найден в default route"; return 1;
      }
      CURL_PROBE=(--noproxy '*' --connect-timeout 3 --max-time 6) ;;
    *) err "AG_PATH: direct или vpn"; return 1 ;;
  esac
  info "DNS: $DNS_IF ($DNS_SOURCE); HTTPS-путь: ${AG_PATH:-direct}. Доступ аккаунта проверяется отдельно."
}

# Публичный IPv4, не loopback/private/link-local/multicast/documentation.
public_ips() {
  perl -ne '
    chomp; next unless /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/;
    my @a=($1,$2,$3,$4); next if grep { $_ > 255 } @a;
    next if $a[0]==0 || $a[0]==10 || $a[0]==127 || $a[0]>=224;
    next if ($a[0]==100 && $a[1]>=64 && $a[1]<=127)
      || ($a[0]==169 && $a[1]==254) || ($a[0]==172 && $a[1]>=16 && $a[1]<=31)
      || ($a[0]==192 && ($a[1]==168 || ($a[1]==0 && ($a[2]==0 || $a[2]==2))))
      || ($a[0]==198 && ($a[1]==18 || $a[1]==19 || ($a[1]==51 && $a[2]==100)))
      || ($a[0]==203 && $a[1]==0 && $a[2]==113);
    print join(".",@a),"\n";
  ' | sort -u
}

dig_a() {
  local out
  out=$(dig -b "$DNS_SOURCE" +short +time=2 +tries=1 A "$1" @"$2" 2>/dev/null | public_ips)
  [ -n "$out" ] || out=$(dig -b "$DNS_SOURCE" +tcp +short +time=2 +tries=1 A "$1" @"$2" 2>/dev/null | public_ips)
  printf '%s\n' "$out"
}

# stdout содержит только адреса; причины отказа идут в stderr.
doh_a_one() {
  local dom="$1" spec="$2" host rest ips proto b64 ip out meta tmp rc
  host="${spec%%|*}"; rest="${spec#*|}"; ips="${rest%%|*}"; proto="${rest##*|}"
  local protocol=(); [ "$proto" = h2 ] && protocol=(--http2)
  b64=$(perl "$HELPER" query "$dom") || return 1
  tmp=$(mktemp "${TMPDIR:-/tmp}/ag_doh.XXXXXX") || return 1
  for ip in ${ips//,/ }; do
    meta=$(curl -sS "${CURL_DNS[@]}" "${protocol[@]}" --max-filesize 65535 \
      --resolve "$host:443:$ip" "https://$host/dns-query?dns=$b64" \
      -H 'accept: application/dns-message' -o "$tmp" \
      -w '%{http_code} %{content_type}' 2>/dev/null); rc=$?
    case "$meta" in
      '200 application/dns-message'*)
        if [ "$rc" -eq 0 ]; then
          out=$(perl "$HELPER" parse "$tmp" "$dom" 2>/dev/null); rc=$?
          if [ "$rc" -eq 0 ]; then
            out=$(printf '%s\n' "$out" | public_ips)
            if [ -n "$out" ]; then rm -f "$tmp"; printf '%s\n' "$out"; return 0; fi
          fi
        fi ;;
    esac
    warn "$host ($ip): нет корректного A/IN ответа ($meta, rc=$rc)" >&2
  done
  rm -f "$tmp"; return 1
}

# Защищённый эталон. UDP применяется только к провайдерам-кандидатам.
ref_net16() {
  local ans
  ans=$(doh_a_one "$1" 'dns.google|8.8.8.8,8.8.4.4|h2')
  [ -n "$ans" ] || ans=$(doh_a_one "$1" 'cloudflare-dns.com|1.1.1.1,1.0.0.1|h2')
  [ -n "$ans" ] || return 1
  printf '%s\n' "$ans" | cut -d. -f1,2 | sort -u
}

# Не принимать другой Google frontend за SNI-прокси.
load_google_ranges() {
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/ag_ranges.XXXXXX") || return 1
  if ! curl -fsS "${CURL_DNS[@]}" --max-filesize 1048576 \
      https://www.gstatic.com/ipranges/goog.json -o "$tmp" 2>/dev/null; then
    rm -f "$tmp"; return 1
  fi
  GOOGLE_NETS=$(perl -MJSON::PP -0777 -ne '
    my $j=decode_json($_); die unless ref($j->{prefixes}) eq "ARRAY";
    my @p=map { $_->{ipv4Prefix} // () } @{$j->{prefixes}};
    die unless @p;
    for (@p) { die unless m{^\d+\.\d+\.\d+\.\d+/\d+$}; print "$_\n"; }
  ' "$tmp" 2>/dev/null)
  local rc=$?; rm -f "$tmp"
  [ "$rc" -eq 0 ] && [ -n "$GOOGLE_NETS" ]
}

not_google() {
  AG_GOOGLE_NETS="$GOOGLE_NETS" perl -e '
    sub n { my @a=split /\./,shift; return unpack("N",pack("C4",@a)); }
    my $ip=n($ARGV[0]);
    for (split /\n/,$ENV{AG_GOOGLE_NETS}) {
      my ($net,$bits)=split m{/}; die if $bits>32;
      my $mask=$bits ? (0xffffffff << (32-$bits)) & 0xffffffff : 0;
      exit 1 if ($ip & $mask)==(n($net) & $mask);
    }
    exit 0;
  ' "$1"
}

# Проверяется только HTTPS-транспорт, не право на генерацию. 404 корня ожидаем.
probe_ip() {
  local out code peer latency
  out=$(curl -sS "${CURL_PROBE[@]}" --resolve "$1:443:$2" "https://$1/" \
    -o /dev/null -w '%{http_code} %{remote_ip} %{time_total}' 2>/dev/null) || return 1
  read -r code peer latency <<< "$out"
  [ "$peer" = "$2" ] || return 1
  case "$code" in 200|204|404) printf '%s\n' "$latency" ;; *) return 1 ;; esac
}

# Три независимых TLS-соединения + запрос к endpoint списка моделей без токена.
# 401 ожидаем для анонимного POST: это проверка транспорта/API, не доступа аккаунта.
probe_api() {
  case "$1" in daily-cloudcode-pa.googleapis.com|cloudcode-pa.googleapis.com) ;;
    *) return 0 ;; esac
  local out code peer elapsed
  out=$(curl -sS "${CURL_PROBE[@]}" --resolve "$1:443:$2" \
    "https://$1/v1internal:fetchAvailableModels" -H 'Content-Type: application/json' \
    --data '{}' -o /dev/null -w '%{http_code} %{remote_ip} %{time_total}' 2>/dev/null) || return 1
  read -r code peer elapsed <<< "$out"
  [ "$code" = 401 ] && [ "$peer" = "$2" ]
}

probe_stable() {
  local round t
  for round in 1 2 3; do
    t=$(probe_ip "$1" "$2") || return 1
    [ "$round" = 3 ] || sleep 1
  done
  probe_api "$1" "$2" || return 1
  printf '%s\n' "$t"
}

# Сравнение текущего hosts-пина напрямую и через текущий default route.
# Не читает токены, не меняет hosts, маршруты или VPN.
dns_check() {
  setup_curl_bypass || return 1
  local domain ip mode out rc code peer elapsed failed=0 found=0
  local args=() request=() url
  info "$(date '+%F %T') default interface: $(route -n get default 2>/dev/null | awk '/interface:/ {print $2; exit}')"
  out=$(curl -sS "${CURL_DNS[@]}" https://www.gstatic.com/generate_204 \
    -o /dev/null -w '%{http_code}' 2>/dev/null); rc=$?
  info "Контроль прямого HTTPS: curl=$rc HTTP=$out (ожидается 204)"
  [ "$rc" -eq 0 ] && [ "$out" = 204 ] || failed=1
  while read -r ip domain; do
    case "$domain" in daily-cloudcode-pa.googleapis.com|cloudcode-pa.googleapis.com|generativelanguage.googleapis.com) ;;
      *) continue ;; esac
    [ "$(printf '%s\n' "$ip" | public_ips)" = "$ip" ] || continue
    found=1
    request=(); url="https://$domain/"
    case "$domain" in *cloudcode-pa.googleapis.com)
      url="https://$domain/v1internal:fetchAvailableModels"
      request=(-H 'Content-Type: application/json' --data '{}') ;;
    esac
    for mode in direct default; do
      args=(--noproxy '*' --connect-timeout 3 --max-time 6)
      [ "$mode" = direct ] && args+=(--interface "$DNS_IF")
      out=$(curl -sS "${args[@]}" "${request[@]}" --resolve "$domain:443:$ip" \
        "$url" -o /dev/null -w '%{http_code}|%{remote_ip}|%{time_total}' 2>/dev/null); rc=$?
      IFS='|' read -r code peer elapsed <<< "$out"
      info "$domain $ip [$mode]: curl=$rc HTTP=${code:-000} peer=${peer:-unknown} time=${elapsed:-unknown}"
      if [ "$mode" = direct ]; then
        if [ "$rc" -ne 0 ] || [ "$peer" != "$ip" ]; then failed=1
        elif [ "${#request[@]}" -gt 0 ]; then [ "$code" = 401 ] || failed=1
        else case "$code" in 200|204|404) ;; *) failed=1 ;; esac; fi
      fi
    done
  done < <(sed -n "/^${MARKER_BEGIN}$/,/^${MARKER_END}$/p" "$HOSTS")
  [ "$found" -eq 1 ] || { warn "Текущих DNS-пинов нет"; return 1; }
  warn "401 для POST без токена ожидаем. Доступ аккаунта и генерация этим не проверены."
  return "$failed"
}

dns_monitor() {
  local samples="${AG_SAMPLES:-12}" interval="${AG_INTERVAL:-5}" i
  case "$samples:$interval" in *[!0-9:]*|:*|*:) err "AG_SAMPLES/AG_INTERVAL должны быть числами 1..60"; return 2 ;; esac
  [ "$samples" -ge 1 ] && [ "$samples" -le 60 ] && [ "$interval" -ge 1 ] && [ "$interval" -le 60 ] || return 2
  info "Мониторинг: $samples замеров, пауза ${interval}s. Можно переключать VPN; Ctrl-C останавливает."
  for ((i=1; i<=samples; i++)); do
    info "Замер $i/$samples"
    dns_check || warn "Прямой путь не прошёл проверку в замере $i"
    [ "$i" -eq "$samples" ] || sleep "$interval"
  done
  return 0
}

select_dns_profile() {
  local profile="${AG_PROFILE:-auto}" app desktop=0 ide=0
  if [ "$profile" = auto ]; then
    find_apps || true
    for app in "${APPS[@]}"; do
      if [ -f "$app/Contents/Resources/app/out/main.js" ]; then ide=1; else desktop=1; fi
    done
    [ -n "$(find_agy)" ] && desktop=1
    if [ "$desktop" -eq 1 ] && [ "$ide" -eq 1 ]; then profile=all
    elif [ "$ide" -eq 1 ]; then profile=ide
    else profile=desktop; fi
  fi
  case "$profile" in
    desktop) DOMAINS=(daily-cloudcode-pa.googleapis.com generativelanguage.googleapis.com) ;;
    ide) DOMAINS=(cloudcode-pa.googleapis.com generativelanguage.googleapis.com) ;;
    all) DOMAINS=(daily-cloudcode-pa.googleapis.com generativelanguage.googleapis.com cloudcode-pa.googleapis.com) ;;
    *) err "AG_PROFILE: ожидается auto, desktop, ide или all"; return 1 ;;
  esac
  info "DNS-профиль: $profile; обязательны ${DOMAINS[*]}"
}

dns_plan() {
  PIN_MAP=""
  select_dns_profile || return 1
  setup_curl_bypass || return 1
  ensure_helper || return 1
  load_google_ranges || { err "Не получены Google IP ranges: классификация неизвестна, применение запрещено."; return 1; }
  local domain ip prov spec ref_blocks ans cand scored t top current sticky missing=0
  for domain in "${DOMAINS[@]}"; do
    ref_blocks=$(ref_net16 "$domain")
    if [ -z "$ref_blocks" ]; then warn "$domain: нет доверенного эталона"; missing=1; continue; fi
    cand=""
    # DoH первым: DNS-AI умеет подменять daily-cloudcode.
    for spec in "${DOH_PROVIDERS[@]}"; do
      ans=$(doh_a_one "$domain" "$spec")
      [ -n "$ans" ] && info "$domain @ ${spec%%|*}: $(echo "$ans" | tr '\n' ' ')"
      cand="$cand $ans"
    done
    for prov in "${PROVIDERS[@]}"; do
      ans=$(dig_a "$domain" "$prov")
      [ -n "$ans" ] && info "$domain @ $prov: $(echo "$ans" | tr '\n' ' ')"
      cand="$cand $ans"
    done
    cand=$(printf '%s\n' $cand | public_ips)
    scored=""; sticky=""
    current=$(managed_ip "$domain")
    while IFS= read -r ip; do
      [ -n "$ip" ] || continue
      if printf '%s\n' "$ref_blocks" | grep -qx "${ip%.*.*}" || ! not_google "$ip"; then
        info "$domain $ip: Google/эталон, не прокси"; continue
      fi
      if t=$(probe_stable "$domain" "$ip"); then
        info "$domain $ip: 3 TLS-пробы пройдены (${AG_PATH:-direct}) (${t}s), доступ аккаунта ещё не проверен"
        scored="$scored$t $ip\n"
        [ "$ip" = "$current" ] && sticky="$ip"
      else
        warn "$domain $ip: HTTPS-проба (${AG_PATH:-direct}) не пройдена"
      fi
    done <<< "$cand"
    # Один активный адрес: несколько строк hosts не гарантируют failover.
    top="$sticky"
    [ -n "$top" ] || top=$(printf '%b' "$scored" | LC_ALL=C sort -n | head -1 | awk '{print $2}')
    if [ -n "$top" ]; then PIN_MAP="$PIN_MAP$domain:$top|"
    else missing=1; warn "$domain: нет доступного кандидата"; fi
  done
  if [ "$missing" -ne 0 ]; then
    PIN_MAP=""
    err "План неполный. Hosts сохранён; нужен доступный прокси для каждого обязательного домена."
    return 1
  fi
  ok "Полный DNS-план: $PIN_MAP"
  warn "План подтверждает только HTTPS. Для проверки региона нужен запрос модели в приложении."
}

# Изменения маршрутов старого скрипта не удаляем: у них нет записи о владельце.
# DNS-only режим применяется, когда текущий маршрут совпадает с проверенным.
check_apply_route() {
  [ "$HOSTS" != /etc/hosts ] && return 0
  local entry ip dev entries
  IFS='|' read -r -a entries <<< "${PIN_MAP%|}"
  for entry in "${entries[@]}"; do
    ip="${entry#*:}"
    dev=$(route -n get -inet "$ip" 2>/dev/null | awk '/interface:/ {print $2; exit}')
    if [ "${AG_PATH:-direct}" = vpn ]; then
      case "$dev" in utun*|ipsec*|ppp*|tun*|tap*) continue ;; esac
      err "$ip: VPN-план, но маршрут через ${dev:-неизвестно}; hosts сохранён"; return 1
    fi
    [ "$dev" = "$DNS_IF" ] || {
      err "$ip: маршрут через ${dev:-неизвестно}, проба была через $DNS_IF. Выключи VPN и повтори --dns-apply."
      return 1
    }
  done
}

flush_hosts_cache() {
  [ "$HOSTS" = /etc/hosts ] || return 0
  dscacheutil -flushcache 2>/dev/null
  killall -HUP mDNSResponder 2>/dev/null || true
}

# Под lock строится весь файл; rename только после успешной записи и бэкапа.
# Поддерживает также откат через пустой PIN_MAP, сохраняя чужие строки.
replace_hosts_block() (
  lock="$HOSTS.ag_lock"; tmp=""
  [ -f "$HOSTS" ] && [ ! -L "$HOSTS" ] || { err "Hosts должен быть обычным файлом без symlink"; exit 1; }
  mkdir "$lock" 2>/dev/null || { err "Hosts занят другим запуском ($lock)"; exit 1; }
  trap 'rm -f "$tmp" "$lock/original"; rmdir "$lock" 2>/dev/null' EXIT
  tmp=$(mktemp "$HOSTS.ag_tmp.XXXXXX") || exit 1
  cp -p "$HOSTS" "$lock/original" || exit 1
  cp -p "$lock/original" "$tmp" || exit 1
  AG_PIN_MAP="$PIN_MAP" perl - "$tmp" <<'HOSTS_PERL'
use strict; use warnings;
my $f=shift;
open my $in,'<:raw',$f or die $!; local $/; my $old=<$in>; close $in;
my ($inside,$seen,$out)=(0,0,'');
for my $line ($old =~ /[^\n]*\n|[^\n]+$/g) {
    if ($line =~ /^# AG_UNLOCKER_HOSTS_BEGIN\r?\n?$/) {
        die "duplicate hosts block\n" if $inside || $seen++;
        $inside=1;
    } elsif ($line =~ /^# AG_UNLOCKER_HOSTS_END\r?\n?$/) {
        die "unexpected hosts end\n" unless $inside; $inside=0;
    } else { $out.=$line unless $inside; }
}
die "unterminated hosts block\n" if $inside;
my $map=$ENV{AG_PIN_MAP};
if (length $map) {
    $out.="\n" if length($out) && $out !~ /\n$/;
    $out.="# AG_UNLOCKER_HOSTS_BEGIN\n";
    my %seen;
    for my $entry (split /\|/,$map) {
        my ($d,$ip)=split /:/,$entry,-1;
        die "invalid pin\n" unless defined($ip)
          && $d =~ /\A(?:daily-cloudcode-pa|generativelanguage|cloudcode-pa)\.googleapis\.com\z/
          && $ip =~ /\A\d{1,3}(?:\.\d{1,3}){3}\z/ && !$seen{$d}++;
        die "invalid IPv4\n" if grep { $_>255 } split /\./,$ip;
        $out.="$ip $d\n";
    }
    $out.="# AG_UNLOCKER_HOSTS_END\n";
}
open my $fh,'>:raw',$f or die $!; print {$fh} $out or die $!; close $fh or die $!;
HOSTS_PERL
  [ "$?" -eq 0 ] || exit 1
  cmp -s "$HOSTS" "$lock/original" || { err "Hosts изменился другим процессом; повтори план"; exit 1; }
  cmp -s "$HOSTS" "$tmp" && exit 0
  # Защита от подмены backup symlink. Бэкап предыдущего состояния рядом с hosts.
  [ ! -L "$HOSTS.ag_backup" ] || exit 1
  cp -p "$HOSTS" "$HOSTS.ag_backup" || exit 1
  mv -f "$tmp" "$HOSTS" || exit 1
)

write_hosts_block() {
  [ -n "$PIN_MAP" ] || { err "Пустой DNS-план"; return 1; }
  check_apply_route || return 1
  replace_hosts_block || { err "Ошибка записи hosts; новый план не применён"; return 1; }
  flush_hosts_cache
  ok "DNS-пины записаны. Перезапусти Antigravity и проверь запрос модели."
}

dns_pin() { dns_plan && write_hosts_block; }

# Только единственный управляемый IP домена. Не использовать случайные строки hosts.
managed_ip() {
  local values
  values=$(sed -n "/^${MARKER_BEGIN}$/,/^${MARKER_END}$/p" "$HOSTS" 2>/dev/null |
    awk -v d="$1" 'NF==2 && $2==d {print $1}')
  [ -n "$values" ] && [ "$(printf '%s\n' "$values" | wc -l | tr -d ' ')" = 1 ] || return 1
  [ "$(printf '%s\n' "$values" | public_ips)" = "$values" ] || return 1
  printf '%s\n' "$values"
}

current_pins_healthy() {
  local domain ip t
  PIN_MAP=""
  for domain in "${DOMAINS[@]}"; do
    ip=$(managed_ip "$domain") || return 1
    t=$(probe_stable "$domain" "$ip") || return 1
    PIN_MAP="$PIN_MAP$domain:$ip|"
  done
  check_apply_route || return 1
}

# Полный новый план или сохранение старого. Два последовательных провала
# отделяют временный сетевой сбой от необходимости переполучить кандидатов.
dns_repair() {
  select_dns_profile || return 1
  setup_curl_bypass || return 1
  ensure_helper || return 1
  if current_pins_healthy; then
    ok "$(date '+%F %T') Текущие пины прошли повторные проверки; сохранены."
    return 0
  fi
  warn "Первая проверка пинов не прошла; повтор через 5 секунд."
  sleep 5
  if current_pins_healthy; then
    ok "Повторная проверка успешна; переключение не требуется."
    return 0
  fi
  info "$(date '+%F %T') Повторный сбой: получаю новый полный DNS-план."
  dns_plan && write_hosts_block
}

# Запуск в терминале: sudo ... --dns-auto. Работает без подключения к чату.
# Не перезапускает приложение и не меняет бинарные патчи/маршруты.
dns_auto() (
  auto_lock="$HOSTS.ag_auto_lock"
  auto_interval="${AG_AUTO_INTERVAL:-30}"
  auto_cycles="${AG_AUTO_CYCLES:-0}"
  case "$auto_interval:$auto_cycles" in *[!0-9:]*|:*|*:) err "Некорректные параметры auto"; exit 2 ;; esac
  [ "$auto_interval" -ge 15 ] && [ "$auto_interval" -le 3600 ] &&
    [ "$auto_cycles" -ge 0 ] && [ "$auto_cycles" -le 10000 ] || exit 2
  [ -w "$HOSTS" ] || { err "Нужны права записи hosts (запусти через sudo)"; exit 1; }
  mkdir "$auto_lock" 2>/dev/null || { err "DNS auto уже работает или остался lock: $auto_lock"; exit 1; }
  trap 'rmdir "$auto_lock" 2>/dev/null; [ -z "$HELPER" ] || rm -f "$HELPER"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  auto_tick=0; auto_delay="$auto_interval"; auto_refreshed=$(date +%s)
  info "DNS auto: путь ${AG_PATH:-direct}, интервал от ${auto_interval}s; Ctrl-C — остановить."
  while true; do
    auto_tick=$((auto_tick+1))
    auto_now=$(date +%s)
    auto_ok=1
    if [ $((auto_now-auto_refreshed)) -ge 600 ]; then
      info "Плановая перепроверка провайдеров (раз в 10 минут)."
      if dns_plan && write_hosts_block; then auto_ok=0; auto_refreshed="$auto_now"; fi
    elif dns_repair; then
      auto_ok=0
    fi
    if [ "$auto_ok" -eq 0 ]; then
      auto_delay="$auto_interval"
    else
      warn "$(date '+%F %T') Восстановить пины не удалось; прежний hosts сохранён. Следующая попытка через ${auto_delay}s."
    fi
    [ "$auto_cycles" -gt 0 ] && [ "$auto_tick" -ge "$auto_cycles" ] && break
    sleep "$auto_delay"
    auto_delay=$((auto_delay*2))
    [ "$auto_delay" -le 300 ] || auto_delay=300
    [ "$auto_delay" -ge "$auto_interval" ] || auto_delay="$auto_interval"
  done
)

# Автоматические изменения маршрутов отключены: старый код удалял чужие /32.
ensure_pin_routes() { return 0; }
drop_pin_routes() { return 0; }

remove_hosts_block() {
  local PIN_MAP=""
  replace_hosts_block || { err "Не удалось удалить hosts-блок"; return 1; }
  flush_hosts_cache
  ok "DNS-блок удалён; остальные записи сохранены."
}

# ---------------------------------------------------------------- watchdog
# Авто-репатч после обновлений (порт watchdog.rs оригинала): settle-правило
# (файл патчится только когда size:mtime стабильны два тика), сигнатура не
# найдена -> файл не трогаем до следующей его смены, полный откат (пункт 5)
# выключает watchdog флагом-отказом — явное «не надо» уважается.
WATCH_LABEL="com.asalio123.agunlocker.watch"
WATCH_PLIST="$HOME/Library/LaunchAgents/$WATCH_LABEL.plist"
DECLINE_FLAG="$HOME/.ag_unlocker_no_watch"
WATCH_STATE="${TMPDIR:-/tmp}/.ag_watch_state"
WATCH_LOG="/tmp/ag_unlocker_watch.log"

f_sig() { stat -f '%z:%m' "$1" 2>/dev/null || echo absent; }
state_name() { echo "$1" | md5 -q; }

watch_loop() {
  mkdir -p "$WATCH_STATE"
  find_apps 2>/dev/null || true
  echo "$(date '+%F %T') watchdog стартанул (pid $$)" >> "$WATCH_LOG"
  local tick=0
  while true; do
    if [ -f "$DECLINE_FLAG" ]; then
      echo "$(date '+%F %T') decline-флаг — выход" >> "$WATCH_LOG"; exit 0
    fi
    local targets="" APP f
    local agy; agy=$(find_agy)
    [ -n "$agy" ] && targets="$agy
"
    for APP in "${APPS[@]}"; do
      for f in "$APP"/Contents/Resources/bin/language_server* \
               "$APP"/Contents/Resources/app/extensions/antigravity/bin/language_server* \
               "$APP/Contents/Resources/app/out/main.js" \
               "$APP/Contents/Resources/app/extensions/antigravity/dist/extension.js"; do
        [ -f "$f" ] && targets="$targets$f
"
      done
    done
    local repatched=0
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      local cur st last pending
      cur=$(f_sig "$f"); [ "$cur" = "absent" ] && continue
      st="$WATCH_STATE/$(state_name "$f")"
      last=""; pending=0
      [ -f "$st" ] && { last=$(sed -n 1p "$st"); pending=$(sed -n 2p "$st"); }
      if [ "$cur" != "$last" ]; then
        printf '%s\n1\n' "$cur" > "$st"   # сменился — ждём второй тик (settle)
        continue
      fi
      [ "$pending" = "1" ] || continue
      ensure_helper
      case "$f" in
        *.js)
          local mode="main"
          case "$f" in *extension.js) mode="ext" ;; esac
          local out rc
          out=$(perl "$HELPER" "$mode" "$f" 2>&1); rc=$?
          case $rc in
            0) echo "$(date '+%F %T') repatch JS: $f" >> "$WATCH_LOG"; repatched=1 ;;
            2) : ;;
            *) echo "$(date '+%F %T') JS $f: rc=$rc $out (жду смены файла)" >> "$WATCH_LOG" ;;
          esac
          ;;
        *)
          local n rc
          n=$(perl "$HELPER" bpatch "$f" 2>/dev/null); rc=$?
          case $rc in
            0) codesign --force --sign - "$f" 2>/dev/null
               echo "$(date '+%F %T') repatch bin ($n вхожд.): $f" >> "$WATCH_LOG"; repatched=1 ;;
            2) : ;;
            *) echo "$(date '+%F %T') bin $f: нет сигнатуры/ошибка rc=$rc (жду смены файла)" >> "$WATCH_LOG" ;;
          esac
          ;;
      esac
      printf '%s\n0\n' "$cur" > "$st"
    done <<< "$targets"
    if [ "$repatched" = "1" ]; then
      for APP in "${APPS[@]}"; do
        xattr -dr com.apple.quarantine "$APP" 2>/dev/null
        codesign --force --deep --sign - "$APP" 2>/dev/null
      done
      echo "$(date '+%F %T') бандлы переподписаны" >> "$WATCH_LOG"
    fi
    # DNS обновляется вручную (--dns-apply): LaunchAgent не имеет прав на
    # системный hosts, а изменение сети требует новой проверки интерфейса.
    sleep 2
  done
}

install_watchdog() {
  local self; self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  rm -f "$DECLINE_FLAG"
  cat > "$WATCH_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$WATCH_LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$self</string><string>--watch</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$WATCH_LOG</string>
  <key>StandardErrorPath</key><string>$WATCH_LOG</string>
</dict></plist>
EOF
  launchctl bootout "gui/$(id -u)/$WATCH_LABEL" 2>/dev/null
  if launchctl bootstrap "gui/$(id -u)" "$WATCH_PLIST" 2>/dev/null; then
    ok "Watchdog установлен (LaunchAgent, KeepAlive). Лог: $WATCH_LOG"
    info "После автообновления Antigravity патч восстановится сам через ~5 секунд."
    info "Если файлы приложения принадлежат root — watchdog напишет в лог, что нужен ручной запуск."
  else
    err "launchctl bootstrap не удался"; return 1
  fi
}

uninstall_watchdog() {
  launchctl bootout "gui/$(id -u)/$WATCH_LABEL" 2>/dev/null && ok "Watchdog остановлен"
  rm -f "$WATCH_PLIST"
}

# ---------------------------------------------------------------- status
show_status() {
  find_apps || { err "Antigravity не найден"; return 1; }
  local APP
  for APP in "${APPS[@]}"; do
    info "Установка: $APP"
    if [ -f "$APP/Contents/Resources/app/out/main.js" ]; then
      say "    продукт: Antigravity IDE"
      if tail -c 200 "$APP/Contents/Resources/app/out/main.js" | grep -q "^// UNLOCKED"; then
        ok "IDE main.js: пропатчен"
      else
        warn "IDE main.js: НЕ пропатчен"
      fi
    else
      say "    продукт: Antigravity Desktop"
      check_arch "$APP"
    fi
    collect_targets "$APP"
    local f in_cnt out_cnt
    for f in "${TARGETS[@]}"; do
      in_cnt=$(perl -0777 -ne 'my $c=()=/ineligible/g; print $c' "$f" 2>/dev/null || echo 0)
      out_cnt=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$f" 2>/dev/null || echo 0)
      if [ "$out_cnt" -gt 0 ]; then
        ok "пропатчен: $f (inexigible: $out_cnt)"
      elif [ "$in_cnt" -gt 0 ]; then
        warn "НЕ пропатчен: $f (ineligible: $in_cnt)"
      else
        warn "строки нет — новая сборка?: $f"
      fi
    done
  done
  local agy; agy=$(find_agy)
  if [ -n "$agy" ]; then
    local o; o=$(perl -0777 -ne 'my $c=()=/inexigible/g; print $c' "$agy" 2>/dev/null || echo 0)
    if [ "$o" -gt 0 ]; then ok "CLI: agy пропатчен ($o вхожд.): $agy"; else warn "CLI: agy НЕ пропатчен: $agy"; fi
  fi
  if grep -q "$MARKER_BEGIN" "$HOSTS" 2>/dev/null; then
    ok "hosts-блок:"
    sed -n "/^${MARKER_BEGIN}$/,/^${MARKER_END}$/p" "$HOSTS" | sed '1d;$d' | sed 's/^/    /'
  else
    info "hosts-блока нет (режим «без VPN» не настроен)"
  fi
}

# ---------------------------------------------------------------- menu / main
[ "${BASH_SOURCE[0]}" != "$0" ] && return 0
trap '[ -z "$HELPER" ] || rm -f "$HELPER"' EXIT

case "${1:-}" in
  --watch) watch_loop; exit 0 ;;
  --help)
    printf '%s\n' 'AG Unlocker: --diagnose | --dns-plan | --dns-check | --dns-monitor | --dns-apply | --dns-revert | --dns-repair | --dns-auto' \
      'AG_PROFILE=auto|desktop|ide|all (auto: все обнаруженные продукты)' \
      'AG_PATH=direct|vpn; AG_AUTO_INTERVAL=30 (15..3600 секунд)' \
      'AG_INTERFACE=en0 (необязательно); AG_HOSTS=/tmp/hosts_test (изолированная запись)' \
      'План без sudo. AG_PATH=direct — физический путь; vpn — проверять и применять через VPN.'
    exit 0 ;;
  --dns-check) dns_check; exit $? ;;
  --dns-monitor) dns_monitor; exit $? ;;
  --diagnose) show_status; dns_plan; exit $? ;;
  --dns-plan) dns_plan; exit $? ;;
  --dns-auto) dns_auto; exit $? ;;
  --dns-repair) dns_repair; exit $? ;;
  --dns-apply) dns_pin; exit $? ;;
  --dns-revert) remove_hosts_block; exit $? ;;
  '') ;;
  *) err "Неизвестный аргумент: $1 (см. --help)"; exit 2 ;;
esac

find_apps || true
AGY_BIN=$(find_agy)
if [ ${#APPS[@]} -gt 0 ] || [ -n "$AGY_BIN" ]; then
  [ ${#APPS[@]} -gt 0 ] && { say "Найдено бандлов: ${#APPS[@]}"; printf '  - %s\n' "${APPS[@]}"; }
  [ -n "$AGY_BIN" ] && say "  - CLI: $AGY_BIN"
else
  warn "Antigravity не найден. Установи Desktop, IDE или CLI с https://antigravity.google/download и перезапусти скрипт."
fi

while true; do
  say ""
  say "===== Antigravity анлокер для macOS ====="
  say " 1) Разблокировать (патч + DNS-пин, все найденные бандлы)"
  say " 2) Только патч (для режима с VPN)"
  say " 3) Обновить DNS-пин (проверка прямого соединения)"
  say " 4) Статус / диагностика"
  say " 5) Полный откат (снять патч и вернуть всё как было)"
  if [ -f "$WATCH_PLIST" ]; then
    say " 6) Watchdog: ВКЛЮЧЁН (авто-репатч после обновлений) — выключить"
  else
    say " 6) Watchdog: выключен — включить авто-репатч после обновлений"
  fi
  say " 0) Выход"
  printf "Выбор: "
  read -r choice || { say ""; exit 0; }
  case "$choice" in
    1) [ ${#APPS[@]} -eq 0 ] && [ -z "$(find_agy)" ] && { err "Antigravity не найден"; continue; }
       kill_processes
       for APP in "${APPS[@]}"; do patch_install "$APP"; done
       patch_cli
       dns_pin ;;
    2) [ ${#APPS[@]} -eq 0 ] && [ -z "$(find_agy)" ] && { err "Antigravity не найден"; continue; }
       kill_processes
       for APP in "${APPS[@]}"; do patch_install "$APP"; done
       patch_cli ;;
    3) dns_pin ;;
    4) show_status ;;
    5) for APP in "${APPS[@]}"; do kill_processes; revert_install "$APP"; done
       revert_cli
       remove_hosts_block
       uninstall_watchdog
       touch "$DECLINE_FLAG"
       ok "Полный откат завершён." ;;
    6) if [ -f "$WATCH_PLIST" ]; then
         uninstall_watchdog; touch "$DECLINE_FLAG"; ok "Watchdog выключен."
       else
         install_watchdog
       fi ;;
    0) exit 0 ;;
    *) warn "Неизвестный пункт меню" ;;
  esac
done
