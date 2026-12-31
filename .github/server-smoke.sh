#!/usr/bin/env bash
# تست خودکار کد سرور پیش از انتشار: خطای نحوی PHP + نصب روی SQLite + چند درخواست اصلی
set -euo pipefail
S="$1"; A="$S/app"; P=8090; Q=8091
echo "== php lint"; bad=0
while IFS= read -r -d '' f; do php -l "$f" >/dev/null 2>/tmp/lint.err || { cat /tmp/lint.err; bad=1; }; done < <(find "$S" -name '*.php' -print0)
[ $bad = 0 ] || { echo "::error::PHP syntax error"; exit 1; }
mkdir -p "$A/storage"
cat > "$A/config.php" <<PHP
<?php
return ['db'=>['dsn'=>'${DB_DSN:-sqlite:$A/storage/ci.db}','user'=>'${DB_USER:-}','pass'=>'${DB_PASS:-}'],
'secret'=>'$(openssl rand -hex 32)','master_key'=>'$(openssl rand -hex 32)',
'sms'=>['provider'=>'log','api_key'=>'x','template'=>'t'],
'limits'=>['phone_gap_sec'=>1,'phone_per_hour'=>99,'phone_per_day'=>99,'ip_per_hour'=>999,'ip_per_day'=>999,'global_per_day'=>9999,'verify_attempts'=>5,'ip_verify_hour'=>999],
'otp_ttl_sec'=>120,'token_days'=>180,'ip_header'=>'',
'backup'=>['dir'=>'$A/storage/backups','max_mb'=>25,'keep'=>['manual'=>5,'d'=>7,'w'=>5,'m'=>6]],
'admin'=>['user'=>'admin','pass_hash'=>password_hash('x',PASSWORD_DEFAULT),'phone'=>'09120000000','allow_ips'=>[]],
'offsite'=>['url'=>'','token'=>'','key'=>'','local_dir'=>'$A/storage/sb','keep_local'=>7],'enforce_plans'=>false,'plans'=>[],'debug'=>true];
PHP
[ -e "$S/tazmin_app" ] || ln -s "$A" "$S/tazmin_app"
echo "== migrate"; php "$A/install.php" migrate
echo "== cron"; php "$A/cron.php" health >/dev/null
php -S 127.0.0.1:$P -t "$S/public_api" "$S/public_api/index.php" >/tmp/php-api.log 2>&1 & PA=$!
(cd "$S/public_api/admin" && php -S 127.0.0.1:$Q >/tmp/php-adm.log 2>&1) & PB=$!
trap 'kill $PA $PB 2>/dev/null || true' EXIT
sleep 2
H=(-H 'X-TT-Client: web/L2' -H 'Accept: application/json')
chk() { # $1=name $2=url $3=expect-code $4=grep
  local o c; o=$(curl -s -o /tmp/body -w '%{http_code}' "${@:5}" "$2") || true; c=$o
  if [ "$c" != "$3" ] || ! grep -q -- "$4" /tmp/body; then echo "::error::$1 → $c"; head -c 400 /tmp/body; echo; tail -20 /tmp/php-api.log; exit 1; fi
  echo "ok  $1 ($c)"
}
chk ping       "http://127.0.0.1:$P/v1/ping"            200 '"ok"' "${H[@]}"
chk manifest   "http://127.0.0.1:$P/v1/app/manifest.webmanifest" 200 'ttdata'
chk appicon    "http://127.0.0.1:$P/v1/app/icon-512.png" 200 ''
chk health     "http://127.0.0.1:$P/v1/health"          200 '"ok"' "${H[@]}"
chk latest     "http://127.0.0.1:$P/v1/app/latest?d=00" 404 'none' "${H[@]}"
chk manifest   "http://127.0.0.1:$P/v1/app/ui-manifest" 404 'no web' "${H[@]}"
chk appcfg     "http://127.0.0.1:$P/v1/appcfg"          200 '{'    "${H[@]}"
# فرستادن تکه‌تکهٔ فایل بزرگ (deploy part): دو تکه باید سر هم شوند
DK=$(openssl rand -hex 32); (cd "$A" && php -r 'require "bootstrap.php"; setting_set("deploy_key", $argv[1]);' "$DK")
head -c 300000 /dev/urandom > /tmp/dp.bin; split -b 150000 -d -a 2 /tmp/dp.bin /tmp/dp.p
dpush() { local f=$1 tag=$2 sha ts sig; sha=$(sha256sum "$f"|cut -d' ' -f1); ts=$(date +%s); sig=$(printf '%s' "part|$tag|$sha|$ts" | openssl dgst -sha256 -hmac "$DK" -r | cut -d' ' -f1)
  curl -s -X PUT --data-binary @"$f" -H 'Content-Type: application/octet-stream' -H 'X-TT-Client: deploy/L2' -H "X-Kind: part" -H "X-Tag: $tag" -H "X-Sha256: $sha" -H "X-Ts: $ts" -H "X-Sig: $sig" "http://127.0.0.1:$P/v1/deploy"; }
o1=$(dpush /tmp/dp.p00 apk.v999.1.2); echo "$o1" | grep -q 'part 1' || { echo "::error::deploy part1 $o1"; exit 1; }
o2=$(dpush /tmp/dp.p01 apk.v999.2.2); echo "$o2" | grep -q '"ok":true' && ! echo "$o2" | grep -q 'part 2' || { echo "::error::deploy part2 $o2"; exit 1; }
[ -z "$(ls "$A/storage/push/parts" 2>/dev/null)" ] || { echo "::error::deploy parts left"; exit 1; }
echo "ok  deploy-parts"
# پنل پیامک دوم: بار اول پنل اول، «ارسال دوباره» با پنل دوم، و «فقط پنل دوم»
SL="$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log"; rm -f "$SL"
php -r 'require "'"$A"'/bootstrap.php"; setting_set("sms2_provider","log"); setting_set("sms2_key",seal("k")); setting_set("sms2_tpl","t"); sms_send_code("09125556666","111111"); sms_send_code("09125556666","222222"); sms_send_code("09125557777","333333",2); setting_set("sms2_provider","");'
grep -q '^09125556666 111111$' "$SL" && grep -q '^09125556666 222222 \[p2\]$' "$SL" && grep -q '^09125557777 333333 \[p2\]$' "$SL" || { echo "::error::sms2 failover"; cat "$SL"; exit 1; }
echo "ok  sms2-failover"
rm -f "$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log"
chk otp-send   "http://127.0.0.1:$P/v1/otp/send"        200 '"ok"' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444"}'
CODE=$(awk '/^09123334444 [0-9]+$/{c=$2} END{print c}' "$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log")
[ -n "$CODE" ] || { echo "::error::no otp code"; exit 1; }
chk otp-verify "http://127.0.0.1:$P/v1/otp/verify"      200 'token' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444","code":"'"$CODE"'"}'
TOK=$(php -r '$j=json_decode(file_get_contents("/tmp/body"),true);echo $j["token"]??"";')
chk me         "http://127.0.0.1:$P/v1/me"              200 '09123334444' "${H[@]}" -H "Authorization: Bearer $TOK"
# خواندن خانه‌به‌خانهٔ جدول فاکتور (اگر Tesseract روی این سرور باشد)
if command -v tesseract >/dev/null; then
  chk ocr-cells "http://127.0.0.1:$P/v1/ocr/text" 200 '"cells"' "${H[@]}" -X POST -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{"cells":["iVBORw0KGgoAAAANSUhEUgAAAHgAAAAoCAAAAAAQgWH5AAABCElEQVR4XmP8zzAwgGlgrGUYtZh+YDSO6QZGg5puYDSo6QaQg/pDAj8DA8M8W4NdDN/CHYy3ghyxjZNWTvmPADaT+P//f2X397rG/87u/8/k/////8mSF0kBNQGyxc//8///f33V/y+i/9/9/L9b5f///1kr+alpGxJAtvg/yOL///8vSPr//38M157//w8HQIWoD7BYfEf7FcieDbH/f5g/paPFn41P/P+f8/v/H6H/S7Xs7Zljqe9bEMDw8b+gZf///49d/f+QJVgBreKYEaWxJ/CBYX6uCQPPlkfx/9gma4ByksAH2uQnVIvpCEbLarqB0aCmGxgNarqB0aCmGxgNarqBkRfUAIwruaBVWJpDAAAAAElFTkSuQmCC","iVBORw0KGgoAAAANSUhEUgAAAHgAAAAoCAAAAAAQgWH5AAABCElEQVR4XmP8zzAwgGlgrGUYtZh+YDSO6QZGg5puYDSo6QaQg/pDAj8DA8M8W4NdDN/CHYy3ghyxjZNWTvmPADaT+P//f2X397rG/87u/8/k/////8mSF0kBNQGyxc//8///f33V/y+i/9/9/L9b5f///1kr+alpGxJAtvg/yOL///8vSPr//38M157//w8HQIWoD7BYfEf7FcieDbH/f5g/paPFn41P/P+f8/v/H6H/S7Xs7Zljqe9bEMDw8b+gZf///49d/f+QJVgBreKYEaWxJ/CBYX6uCQPPlkfx/9gma4ByksAH2uQnVIvpCEbLarqB0aCmGxgNarqB0aCmGxgNarqBkRfUAIwruaBVWJpDAAAAAElFTkSuQmCC"],"psm":7,"lang":"fas"}'
else
  chk ocr-cells "http://127.0.0.1:$P/v1/ocr/text" 503 'noocr' "${H[@]}" -X POST -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{"cells":["iVBORw0KGgoAAAANSUhEUgAAAHgAAAAoCAAAAAAQgWH5AAABCElEQVR4XmP8zzAwgGlgrGUYtZh+YDSO6QZGg5puYDSo6QaQg/pDAj8DA8M8W4NdDN/CHYy3ghyxjZNWTvmPADaT+P//f2X397rG/87u/8/k/////8mSF0kBNQGyxc//8///f33V/y+i/9/9/L9b5f///1kr+alpGxJAtvg/yOL///8vSPr//38M157//w8HQIWoD7BYfEf7FcieDbH/f5g/paPFn41P/P+f8/v/H6H/S7Xs7Zljqe9bEMDw8b+gZf///49d/f+QJVgBreKYEaWxJ/CBYX6uCQPPlkfx/9gma4ByksAH2uQnVIvpCEbLarqB0aCmGxgNarqB0aCmGxgNarqBkRfUAIwruaBVWJpDAAAAAElFTkSuQmCC"],"psm":7}'
fi
chk admin      "http://127.0.0.1:$Q/"                   200 'ورود مدیر'
# پنل بعد از ورود (نشست ساختگی؛ همان مسیری که با کوکی اجرا می‌شود)
SK=$(php -r 'echo bin2hex(random_bytes(32));'); CS=$(php -r 'echo bin2hex(random_bytes(32));')
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO admin_sess (sh, created, last, ip, stage, csrf) VALUES (?,?,?,?,2,?)", [App::hmac("adm|".$argv[1]), time(), time(), "127.0.0.1", $argv[2]]);' "$SK" "$CS"
for pg in dash users orders coupons sms tickets ops appcfg appmenu news errors ai psp site guard admdev audit plans mail mailcamp wipes hosts company; do
  chk "admin:$pg" "http://127.0.0.1:$Q/?p=$pg" 200 '</html>' -H "Cookie: __Host-tzadm=$SK"
done
# رزرو آنلاین نوبت
php -r 'require "'"$A"'/bootstrap.php"; App::q("UPDATE users SET plan=?, plan_until=? WHERE phone=?", ["basic", time()+86400, "09123334444"]);'; rm -f "$A"/storage/menu-cache/e*.json
chk book-cfg   "http://127.0.0.1:$P/v1/book" 200 'salon-test' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"slug":"salon-test","mode":1,"title":"سالن تست","cfg":{"sv":[{"n":"کوتاهی مو","p":100000,"d":30}],"st":["مریم"],"days":[true,true,true,true,true,true,true],"from":"09:00","to":"20:00","step":30,"ahead":5,"lead":0},"busy":[]}'
chk book-page  "http://127.0.0.1:$P/b/salon-test" 200 'کوتاهی مو' "${H[@]}"
BD=$(php -r 'preg_match_all("#\"d\":\"(\d{4}\\\\/\d{2}\\\\/\d{2})\"#",file_get_contents("/tmp/body"),$m);echo stripslashes($m[1][1]??"");')
[ -n "$BD" ] || { echo "::error::book days"; exit 1; }
chk book-req   "http://127.0.0.1:$P/b/salon-test/req" 200 '"ok":true' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"name":"سارا","phone":"09121112233","sv":0,"st":"","d":"'"$BD"'","t":"10:00"}'
BID=$(php -r '$j=json_decode(file_get_contents("/tmp/body"),true);echo $j["id"]."|".$j["k"];')
chk book-full  "http://127.0.0.1:$P/b/salon-test/req" 409 'busy' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"name":"نگار","phone":"09124445566","sv":0,"st":"","d":"'"$BD"'","t":"10:00"}'
chk book-list  "http://127.0.0.1:$P/v1/book/req" 200 'کوتاهی مو' "${H[@]}" -H "Authorization: Bearer $TOK"
chk book-ok    "http://127.0.0.1:$P/v1/book/req" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"id":'"${BID%%|*}"',"st":1}'
chk book-st    "http://127.0.0.1:$P/b/salon-test/req/${BID%%|*}?k=${BID##*|}" 200 '"st":1' "${H[@]}"
chk book-busy  "http://127.0.0.1:$P/v1/book/busy" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"busy":[{"d":"'"$BD"'","t":"11:00","u":30,"s":"مریم"}]}'
chk book-taken "http://127.0.0.1:$P/b/salon-test/req" 409 'busy' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"name":"نگار","phone":"09124445566","sv":0,"st":"مریم","d":"'"$BD"'","t":"11:00"}'
chk book-404   "http://127.0.0.1:$P/b/no-such-page" 404 'پیدا نشد' "${H[@]}"
# پنل پیامک شخصی با سامانهٔ دیگر (ملی پیامک: بدون بررسی آنلاین کلید)
chk smsown-meli "http://127.0.0.1:$P/v1/sms/own" 200 '"own_prov":"melipayamak"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"prov":"melipayamak","key":"abcdefgh12345678","tpl":"123456"}'
chk smsown-badtpl "http://127.0.0.1:$P/v1/sms/own" 400 'شناسه' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"prov":"smsir","key":"abcdefgh12345678","tpl":"myrem"}'
chk smsown-off "http://127.0.0.1:$P/v1/sms/own/off" 200 '"own":false' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{}'
chk access-pub "http://127.0.0.1:$P/v1/pub/access" 200 '"feats"' "${H[@]}"
# پلن‌ها و امکانات: پلن «پرو» همگام‌سازی بگیرد و نامش عوض شود؛ برنامه باید همین را ببیند
php -r 'require "'"$A"'/bootstrap.php"; setting_set("enforce_plans","1"); App::q("UPDATE users SET plan=?, plan_until=? WHERE phone=?", ["pro", time()+86400, "09123334444"]);'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=plans" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "a=save" --data-urlencode "names[pro]=پروی تست" \
  --data-urlencode "f[pro][multi_device]=1" --data-urlencode "f[pro][orders]=1" --data-urlencode "feats[orders]=سفارش تست" --data-urlencode "notes[pro]=پشتیبانی تلفنی"
chk plans-me   "http://127.0.0.1:$P/v1/me"              200 'پروی تست' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'multi_device' /tmp/body && grep -q 'سفارش تست' /tmp/body && grep -q 'پشتیبانی تلفنی' /tmp/body || { echo "::error::plan editor not applied"; head -c 600 /tmp/body; exit 1; }
chk admin:plans2 "http://127.0.0.1:$Q/?p=plans" 200 'پروی تست' -H "Cookie: __Host-tzadm=$SK"
# گزارش متنی خطاها برای پشتیبانی: بدون دامنه، شماره و IP
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO client_errors (h,msg,stack,route,ver,plat,ua,cnt,users,first_at,last_at,status) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", ["smk1","TypeError: x is null 09121112233","at go (https://secret-host.example.ir/app/index.html:10:5)\nat 5.6.7.8","home","1.2","android","Mozilla",3,2,time(),time(),"new"]);'
chk admin:errrep "http://127.0.0.1:$Q/?p=errors" 200 'errRep' -H "Cookie: __Host-tzadm=$SK"
chk admin:errtxt "http://127.0.0.1:$Q/?p=errors&txt=1" 200 'TypeError: x is null' -H "Cookie: __Host-tzadm=$SK"
grep -q 'secret-host\|09121112233\|5\.6\.7\.8' /tmp/body && { echo "::error::error report leaks"; cat /tmp/body; exit 1; }
grep -q 'index.html:10:5' /tmp/body || { echo "::error::error report lost location"; exit 1; }
# منوی برنامه: ویرایشگر، ذخیره، رسیدن به برنامه، پاک‌سازی ورودی بد، برگشت به پیش‌فرض
chk admin:appmenu "http://127.0.0.1:$Q/?p=appmenu" 200 'mcData' -H "Cookie: __Host-tzadm=$SK"
grep -q 'فاکتور جدید' /tmp/body || { echo "::error::menu catalog missing"; exit 1; }
MJ='{"g":[{"t":"کارهای من","i":"⭐","it":["go:dash","f:ret_s","c:k1","ps:secCard","bad<x>"]}],"ps":[{"t":"اصلی","i":"⚙️","it":["ps:rsZoomCard","go:reports"]}],"psn":{"ps:secCard":{"t":"امنیت","i":"🔐"}},"ov":{"go:dash":{"t":"میز <b>کار","i":"javascript:x"}},"cu":[{"id":"k1","t":"سایت","i":"🌐","to":"javascript:alert(1)"}],"nav":["go:home","c:k1"]}'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=appmenu&sc=web" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "menu=$MJ"
chk menu-web "http://127.0.0.1:$P/v1/appcfg?plat=web" 200 'کارهای من' "${H[@]}"
grep -q 'bad<x>\|javascript\|<b>' /tmp/body && { echo "::error::menu not sanitized"; head -c 600 /tmp/body; exit 1; }
grep -q 'f:ret_s' /tmp/body && grep -q 'ps:rsZoomCard' /tmp/body && grep -q 'psn' /tmp/body || { echo "::error::menu item lost"; exit 1; }
chk menu-android "http://127.0.0.1:$P/v1/appcfg?plat=android" 200 '{' "${H[@]}"
grep -q 'کارهای من' /tmp/body && { echo "::error::web-only menu leaked to android"; exit 1; }
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=appmenu&sc=web" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "reset=1"
chk menu-reset "http://127.0.0.1:$P/v1/appcfg?plat=web" 200 '{' "${H[@]}"
grep -q 'کارهای من' /tmp/body && { echo "::error::menu reset failed"; exit 1; }
# سایت: ناحیهٔ کاربری، دانلود فقط بعد از ثبت‌نام، ایمیل، احراز هویت، کارت
HS=(-H 'Host: tazmintaraz.ir')
chk site-account "http://127.0.0.1:$P/account" 200 'ناحیهٔ کاربری' "${HS[@]}"
for u in "/dl/daftar-taraz.zip" "/v1/shop/plugin.zip"; do t=$(curl -s -D - -o /tmp/pz.zip "${HS[@]}" "http://127.0.0.1:$P$u" | tr -d '\r' | grep -i '^content-type' ); unzip -l /tmp/pz.zip 2>/dev/null | grep -q 'daftar-taraz/daftar-taraz.php' && echo "$t" | grep -qi zip || { echo "::error::plugin download $u ($t)"; exit 1; }; done; echo "✓ plugin download"
c=$(curl -s -o /tmp/aia.json -w '%{http_code}' -X POST "${H[@]}" -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{"q":"امروز چقدر فروختم"}' "http://127.0.0.1:$P/v1/ai/ask"); case "$c" in 200|402|503) echo "✓ ai ask route ($c)";; *) echo "::error::ai ask $c"; cat /tmp/aia.json; exit 1;; esac
c=$(curl -s -o /tmp/aic.json -w '%{http_code}' "${H[@]}" -H "Authorization: Bearer $TOK" "http://127.0.0.1:$P/v1/ai/cfg"); [ "$c" = 200 ] && grep -q '"llm"' /tmp/aic.json && echo "✓ ai cfg llm flag" || { echo "::error::ai cfg $c"; cat /tmp/aic.json; exit 1; }
chk site-dl-lock "http://127.0.0.1:$P/downloads" 200 'اول ثبت‌نام کن' "${HS[@]}"
chk site-iphone "http://127.0.0.1:$P/iphone" 200 'Add to Home Screen' "${HS[@]}"
grep -q "پشتیبان ابری با شمارهٔ موبایل" /tmp/body || { echo "::error::iphone guide"; exit 1; }
cp /tmp/body /tmp/iphone.html
grep -qF "src='https://trustseal.enamad.ir/logo.aspx?id=9498000&Code=" /tmp/iphone.html || { echo "::error::enamad seal missing in footer"; exit 1; }; echo '✓ enamad seal in footer'
grep -q 'rel="canonical"' /tmp/iphone.html && grep -q 'application/ld+json' /tmp/iphone.html && grep -q '"SoftwareApplication"' /tmp/iphone.html || { echo "::error::seo tags"; exit 1; }; echo '✓ seo tags'
c=$(curl -s -o /tmp/blog.html -w '%{http_code}' "${HS[@]}" "http://127.0.0.1:$P/blog/mohasebe-sood-aghsat"); [ "$c" = 200 ] && grep -q 'BlogPosting' /tmp/blog.html && [ "$(curl -s -o /dev/null -w '%{http_code}' "${HS[@]}" "http://127.0.0.1:$P/blog-img/cheque.webp")" = 200 ] || { echo "::error::blog"; exit 1; }; echo '✓ blog'
c=$(curl -s "${HS[@]}" -H 'Content-Type: application/json' -X POST --data '{"i":"0123456789abcdef","g":"food","v":"1.0","c":{"r:pos":3,"b:psCash":2,"bad key":1},"l":{"r:pos":"صندوق"}}' "http://127.0.0.1:$P/v1/app/usage"); echo "$c" | grep -q '"ok":true' || { echo "::error::usage $c"; exit 1; }; echo '✓ usage'
# آمار استفاده: پیش‌فرض خاموش؛ روشن/خاموش و مدت از پنل مدیریت
c=$(curl -s "${HS[@]}" "http://127.0.0.1:$P/v1/pub/usage-cfg"); echo "$c" | grep -q '"on":false' || { echo "::error::usage-cfg default $c"; exit 1; }
c=$(curl -s -o /tmp/uadm.html -w '%{http_code}' "http://127.0.0.1:$Q/?p=usage&d=30" -H "Cookie: __Host-tzadm=$SK"); [ "$c" = 200 ] && grep -q 'usectl' /tmp/uadm.html || { echo "::error::usage admin ctl $c"; exit 1; }
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=usage&d=30" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "a=usectl" --data-urlencode "on=1" --data-urlencode "days=30"
c=$(curl -s "${HS[@]}" "http://127.0.0.1:$P/v1/pub/usage-cfg"); echo "$c" | grep -q '"on":true' || { echo "::error::usage-cfg on $c"; exit 1; }
c=$(curl -s "${HS[@]}" -H 'Content-Type: application/json' -X POST --data '{"i":"0123456789abcdef","g":"food","v":"1.0","c":{"r:pos":1}}' "http://127.0.0.1:$P/v1/app/usage"); echo "$c" | grep -q '"off"' && { echo "::error::usage still off $c"; exit 1; }
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=usage&d=30" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "a=usectl" --data-urlencode "days=30"
c=$(curl -s "${HS[@]}" "http://127.0.0.1:$P/v1/pub/usage-cfg"); echo "$c" | grep -q '"on":false' || { echo "::error::usage-cfg off $c"; exit 1; }; echo '✓ usage on/off from admin'
c=$(curl -s -o /dev/null -w '%{http_code}' "${HS[@]}" "http://127.0.0.1:$P/get/android"); [ "$c" = 302 ] || { echo "::error::/get/android without signup → $c"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; setting_set("dl_reg","0");'
c=$(curl -s -o /dev/null -w '%{http_code}' "${HS[@]}" "http://127.0.0.1:$P/get/android"); [ "$c" != 302 ] || { echo "::error::dl_reg off still locked"; exit 1; }
chk site-dl-open "http://127.0.0.1:$P/downloads" 200 'اندروید' "${HS[@]}"
grep -q 'اول ثبت‌نام کن' /tmp/body && { echo "::error::dl_reg off still shows lock"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; setting_set("dl_reg","1");'
chk me-email   "http://127.0.0.1:$P/v1/me" 200 'ali@example.com' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"first_name":"علی","last_name":"تست","biz_type":"فروشگاه","email":"ali@example.com"}'
chk kyc        "http://127.0.0.1:$P/v1/profile/kyc" 200 'pending' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"nc":"0013542419","birth":"1370/05/20"}'
chk cards      "http://127.0.0.1:$P/v1/profile/cards" 200 '6037' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"card":"6037991234567893","owner":"علی"}'
chk logins     "http://127.0.0.1:$P/v1/profile/logins" 200 'list' "${H[@]}" -H "Authorization: Bearer $TOK"
c=$(curl -s -o /dev/null -w '%{http_code}' "${HS[@]}" -H "Cookie: __Host-tzs=$TOK" "http://127.0.0.1:$P/get/android"); [ "$c" != 302 ] || { echo "::error::/get/android after signup still locked"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; setting_set("mail_cfg", json_encode(["on"=>1,"host"=>"127.0.0.1","port"=>1,"sec"=>"none","from"=>"no-reply@example.com","info"=>"info@example.com"]));'
chk otp-email  "http://127.0.0.1:$P/v1/otp/send-email" 200 'sent' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444"}'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=mailcamp" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "a=send" --data-urlencode "sure=1" --data-urlencode "subj=تخفیف" --data-urlencode "text=سلام {first}" --data-urlencode "code=OFF30"
n=$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM mail_q WHERE camp_id>0")["c"];'); [ "$n" -ge 1 ] || { echo "::error::mail campaign did not queue ($n)"; exit 1; }
VL=$(php -r 'require "'"$A"'/bootstrap.php"; $u=App::one("SELECT * FROM users WHERE phone=?",["09123334444"]); echo parse_url(email_verify_link($u,$u["email"]), PHP_URL_PATH);')
chk verify-email "http://127.0.0.1:$P$VL" 200 'تأیید می‌کنم' "${HS[@]}"
chk verify-email2 "http://127.0.0.1:$P$VL" 200 'تأیید شد' "${HS[@]}" -X POST
chk me-email2  "http://127.0.0.1:$P/v1/me" 200 'ali2@example.com' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"first_name":"علی","last_name":"تست","biz_type":"فروشگاه","email":"ali2@example.com"}'
n=$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM mail_q WHERE kind=\"verify\"")["c"];'); [ "$n" -ge 1 ] || { echo "::error::email verification not sent automatically"; exit 1; }
UIDN=$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT id FROM users WHERE phone=?",["09123334444"])["id"];')
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=plan&uid=$UIDN&plan=adv&days=365&mode=set"
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=plan&uid=$UIDN&plan=basic&days=30&mode=set"
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=ent_over&uid=$UIDN&plan_only=on&f%5Bweb%5D=on&f%5Bfonts%5D=off&lim%5Bdevices%5D=4"
php -r 'require "'"$A"'/bootstrap.php"; $u=App::one("SELECT * FROM users WHERE phone=?",["09123334444"]); $e=entitlements($u);
 if ($e["plan"]!=="basic" || !$e["enforce"] || !in_array("web",$e["features"],true) || in_array("fonts",$e["features"],true) || $e["limits"]["devices"]!==4) { echo "::error::admin downgrade/override failed ".json_encode([$e["plan"],$e["enforce"],$e["limits"]]); exit(1); } echo "✓ plan downgrade + per-customer features
";' || exit 1
chk admin:user-ent "http://127.0.0.1:$Q/?p=user&id=$UIDN" 200 'کنترل امکانات' -H "Cookie: __Host-tzadm=$SK"
chk admin:user-sec "http://127.0.0.1:$Q/?p=user&id=$UIDN" 200 'sec\[holding\]' -H "Cookie: __Host-tzadm=$SK"
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=ent_over&uid=$UIDN&plan_only=on&f%5Bweb%5D=on&sec%5Bimports%5D=on&sec%5Bpos%5D=off"
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/access.php"; $u=App::one("SELECT * FROM users WHERE phone=?",["09123334444"]); $s=access_user($u); $e=entitlements($u);
 if (($s["imports"]??"")!=="on" || ($s["pos"]??"")!=="off" || !in_array("web",$e["features"],true)) { echo "::error::per-user sections failed ".json_encode($s); exit(1); } echo "✓ per-user sections
";' || exit 1
chk admin:access "http://127.0.0.1:$Q/?p=access" 200 'نوع شرکت' -H "Cookie: __Host-tzadm=$SK"
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=access" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=save&f%5Bholding%5D=&off%5Bqrmenu%5D=1&tf%5Bfx%5D=1&t%5Bfx%5D%5Btrading%5D=1&tf%5Bpos%5D=1&td%5Bpos%5D=1"
MW='{"g":[{"t":"منوی همه وب","i":"⭐","it":["go:dash"]}]}'; MX='{"g":[{"t":"منوی وب ویندوز","i":"🖥","it":["go:acc"]}]}'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=appmenu&sc=web" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "menu=$MW"
chk appcfg-webwin-inh "http://127.0.0.1:$P/v1/appcfg?plat=webwin" 200 'منوی همه وب' "${H[@]}"
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=appmenu&sc=webwin" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "menu=$MX"
chk appcfg-webwin "http://127.0.0.1:$P/v1/appcfg?plat=webwin" 200 'منوی وب ویندوز' "${H[@]}"
chk appcfg-webandroid "http://127.0.0.1:$P/v1/appcfg?plat=webandroid" 200 'منوی همه وب' "${H[@]}"
grep -q 'منوی وب ویندوز' /tmp/body && { echo "::error::webwin menu leaked to webandroid"; exit 1; }
chk appcfg-android2 "http://127.0.0.1:$P/v1/appcfg?plat=android" 200 '"cfg"' "${H[@]}"
grep -q 'منوی همه وب\|منوی وب ویندوز' /tmp/body && { echo "::error::web menu leaked to android"; exit 1; }
for sc in web webwin; do curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=appmenu&sc=$sc" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" --data-urlencode "reset=1"; done
chk appcfg-ios "http://127.0.0.1:$P/v1/appcfg?plat=ios" 200 '"cfg"' "${H[@]}"
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/apk.php"; app_ver_set("v300","2.1.0"); if (app_ver_of("v300")!=="2.1.0"||app_ver_of("v5")!=="2.0.5") { echo "::error::app version map"; exit(1);} echo "✓ version map\n";' || exit 1
chk admin:appmenu5 "http://127.0.0.1:$Q/?p=appmenu&sc=webwin" 200 'وب با رابط ویندوز' -H "Cookie: __Host-tzadm=$SK"
chk access-pub2 "http://127.0.0.1:$P/v1/pub/access" 200 '"qrmenu":{"off":true}'
chk access-pub3 "http://127.0.0.1:$P/v1/pub/access" 200 '"fx":{"t":\["trading"\]}'
chk admin:mailcamp2 "http://127.0.0.1:$Q/?p=mailcamp" 200 'تخفیف' -H "Cookie: __Host-tzadm=$SK"
# رمز موقت مشتری از پنل مدیر ← ورود با شماره و رمز
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=setpass&uid=$UIDN&np=Temp-Pass-9876"
chk setpass-login "http://127.0.0.1:$P/v1/otp/verify-pass" 200 'token' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444","password":"Temp-Pass-9876","device":"t"}'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=setpass&uid=$UIDN&np=123"
chk setpass-weak "http://127.0.0.1:$P/v1/otp/verify-pass" 200 'token' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444","password":"Temp-Pass-9876","device":"t"}'
curl -s -o /dev/null -X POST "http://127.0.0.1:$Q/?p=act" -H "Cookie: __Host-tzadm=$SK" --data-urlencode "csrf=$CS" -d "a=nopass&uid=$UIDN"
# پاک کردن کامل اطلاعات با کد پیامکی + ثبت برای مدیر
chk wipe-bad   "http://127.0.0.1:$P/v1/wipe/do" 400 'code' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"confirm":"پاک کن","code":"000000","scope":{"cloud":true}}'
# فضای ابری برای آزمون «اطلاعات پاک‌شده دوباره بالا نرود»
php -r 'require "'"$A"'/bootstrap.php"; setting_set("enforce_plans","0"); App::q("UPDATE users SET ent_over=? WHERE phone=?",[json_encode(["add"=>["multi_device"]]),"09123334444"]); $u=App::one("SELECT id FROM users WHERE phone=?",["09123334444"]); if(!App::one("SELECT id FROM workspaces WHERE owner_id=?",[$u["id"]])) App::q("INSERT INTO workspaces (owner_id,name,rev,created) VALUES (?,?,0,?)",[$u["id"],"t",time()]);'
chk wipe-send  "http://127.0.0.1:$P/v1/verify/send" 200 'ttl' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"purpose":"wipe"}'
WC=$(awk '/^09123334444 [0-9]+$/{c=$2} END{print c}' "$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log")
chk wipe-do    "http://127.0.0.1:$P/v1/wipe/do" 200 'counts' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"confirm":"پاک کن","code":"'"$WC"'","scope":{"device":true,"cloud":true,"backups":true,"sms":true},"dev":{"name":"اندروید تست","pf":"and","ver":"9.9","counts":{"فاکتور":3}}}'
WSI=$(php -r 'require "'"$A"'/bootstrap.php"; $u=App::one("SELECT id FROM users WHERE phone=?",["09123334444"]); $w=App::one("SELECT id,wiped_at FROM workspaces WHERE owner_id=?",[$u["id"]]); echo $w["id"]," ",$w["wiped_at"];')
WSN=${WSI% *}; WSW=${WSI#* }
rm -f "$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log"; sleep 1
chk otp-send2  "http://127.0.0.1:$P/v1/otp/send" 200 '"ok"' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444"}'
CODE2=$(awk '/^09123334444 [0-9]+$/{c=$2} END{print c}' "$(php -r 'echo sys_get_temp_dir();')/tazmin-sms.log")
chk otp-verify2 "http://127.0.0.1:$P/v1/otp/verify" 200 'token' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"phone":"09123334444","code":"'"$CODE2"'"}'
TOK=$(php -r '$j=json_decode(file_get_contents("/tmp/body"),true);echo $j["token"]??"";')
chk push-stale "http://127.0.0.1:$P/v1/sync/push" 409 'wiped' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"wp":0,"ch":[{"c":"invoices","i":"old1","d":{"id":"old1"}}]}'
chk push-noinfo "http://127.0.0.1:$P/v1/sync/push" 409 'wiped' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"ch":[{"c":"invoices","i":"old2","d":{"id":"old2"}}]}'
chk push-fresh "http://127.0.0.1:$P/v1/sync/push" 200 '"n":1' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"wp":'"$WSW"',"ch":[{"c":"invoices","i":"new1","d":{"id":"new1"}}]}'
chk push-otheracct "http://127.0.0.1:$P/v1/sync/push" 409 '"acct"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"ph":"09129998888","wp":'"$WSW"',"ch":[{"c":"invoices","i":"x9","d":{"id":"x9"}}]}'
chk push-sameacct "http://127.0.0.1:$P/v1/sync/push" 200 '"n":1' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"ph":"09123334444","wp":'"$WSW"',"ch":[{"c":"invoices","i":"x10","d":{"id":"x10"}}]}'
# هر «حساب» برنامه کسب‌وکار جدای خودش را روی سرور دارد (همکاران و اطلاعات قاطی نشود)
chk ws-new  "http://127.0.0.1:$P/v1/sync/open" 200 '"owns"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"new":1,"name":"حساب دوم","rename":1}'
WS2=$(php -r '$j=json_decode(file_get_contents("/tmp/body"),true);echo $j["own"]["ws"]??0;')
[ "$WS2" != "0" ] && [ "$WS2" != "$WSN" ] || { echo "::error::second workspace not created ($WS2 vs $WSN)"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("UPDATE users SET ent_over=? WHERE phone=?",[json_encode(["add"=>["multi_device","multi_user","cloud_backup"]]),"09123334444"]);'
chk ws-mem2 "http://127.0.0.1:$P/v1/sync/member" 200 '09121112222' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WS2"',"phone":"09121112222","name":"همکار دوم","perms":{"invoices":["v"]}}'
chk ws-info1 "http://127.0.0.1:$P/v1/sync/info?ws=$WSN" 200 '"owns"' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q '09121112222' /tmp/body && { echo "::error::member of account 2 shows in account 1"; exit 1; } || true
chk ws-info2 "http://127.0.0.1:$P/v1/sync/info?ws=$WS2" 200 '09121112222' "${H[@]}" -H "Authorization: Bearer $TOK"
chk ws-none "http://127.0.0.1:$P/v1/sync/info?ws=-1" 200 '"own":null' "${H[@]}" -H "Authorization: Bearer $TOK"
chk ws-push2 "http://127.0.0.1:$P/v1/sync/push" 200 '"n":1' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WS2"',"ch":[{"c":"invoices","i":"acct2inv","d":{"id":"acct2inv"}}]}'
# گزارش شبانهٔ بله: محاسبه از اسناد همگام‌شده + متن پیگیری بدهی
chk autorep-get "http://127.0.0.1:$P/v1/auto/report" 200 '"hour"' "${H[@]}" -H "Authorization: Bearer $TOK"
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/autorep.php";
$pk=fn($d)=>seal(gzdeflate(json_encode($d,JSON_UNESCAPED_UNICODE),6)); $ws=777; $T=ar_jts(time()); $d=fn($k)=>sprintf("%d/%02d/%02d",intdiv($k,10000),intdiv($k,100)%100,$k%100);
$yd=$d(ar_jts(time()-86400)); $td=$d($T); $soon=$d(ar_jts(time()+2*86400));
$docs=[["invoices","i1",["type"=>"sale","date"=>$td,"items"=>[["name"=>"لامپ","qty"=>2,"price"=>50000]],"taxOn"=>true,"taxPct"=>10,"payments"=>[["amount"=>60000,"method"=>"نقد"]]]],
 ["invoices","i2",["type"=>"sale","date"=>$yd,"dueDate"=>$yd,"items"=>[["name"=>"کابل","qty"=>1,"price"=>100000]],"payments"=>[]]],
 ["invoices","i3",["type"=>"purchase","date"=>$td,"items"=>[["name"=>"x","qty"=>1,"price"=>30000]],"payments"=>[["amount"=>30000,"method"=>"چک","due"=>$soon]]]],
 ["invoices","i4",["type"=>"sale","date"=>$td,"void"=>true,"items"=>[["name"=>"y","qty"=>1,"price"=>999999]]]],
 ["cheques","q1",["dir"=>"in","amount"=>70000,"due"=>$soon,"st"=>"pending"]],["_","settings",["currency"=>"ریال"]],["businesses","b1",["id"=>"b1","name"=>"فروشگاه تست"]]];
foreach($docs as [$c,$r,$x]) App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (?,?,?,?,1,1,0,?)",[$ws,$c,$r,$pk($x),time()]);
$R=ar_report($ws,time()); $t=ar_text($R);
$ok=$R["sale"]==[1,110000.0]&&$R["buy"][0]==1&&$R["in"]==60000.0&&$R["open"]==[2,150000.0]&&$R["over"]==[1,100000.0]&&$R["cin"]==[1,70000.0]&&$R["cout"]==[1,30000.0]&&$R["saleY"][1]==100000.0&&str_contains($t,"فروشگاه تست")&&str_contains($t,"ریال")&&str_contains($t,"۱۰٪");
$b=bot_text(["name"=>"علی","title"=>"فاکتور ۱","amount"=>"۱۰۰ تومان","date"=>"۱۴۰۵/۰۱/۰۱","biz"=>"x","k"=>"o","late"=>7]);
$ok=$ok&&str_contains($b,"پیگیری پرداخت")&&str_contains($b,"۷ روز از آن گذشته");
App::q("DELETE FROM ws_docs WHERE ws_id=?",[$ws]); if(!$ok){echo json_encode($R,JSON_UNESCAPED_UNICODE),"\n",$t,"\n",$b; exit(1);} echo "✓ autorep\n";' || { echo "::error::autorep"; exit 1; }
# پشتیبانی هوشمند: جواب فوری، اولین جواب تیکت، سؤال بی‌ربط بی‌جواب
chk kb-ask "http://127.0.0.1:$P/v1/support/ask" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"q":"رمز قفل برنامه یادم رفته"}'
chk kb-ask-no "http://127.0.0.1:$P/v1/support/ask" 200 '"ok":false' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"q":"آب و هوای فردای تهران"}'
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/tickets.php"; require "'"$A"'/lib/supai.php"; setting_set("bot_on","0");
$u=App::one("SELECT * FROM users ORDER BY id LIMIT 1"); $t1=tk_create($u,"","","تغییر قیمت گروهی","قیمت همه کالاها را چطور یکجا ده درصد گران کنم؟",[],[],"web","1"); $t2=tk_create($u,"","","سوال","آب و هوای فردا چطوره",[],[],"web","1");
App::q("UPDATE tickets SET created=created-120 WHERE id IN (?,?)",[$t1,$t2]); kb_tick(); kb_tick();
$b1=App::q("SELECT who FROM ticket_msgs WHERE ticket_id=?",[$t1])->fetchAll(PDO::FETCH_COLUMN); $b2=App::q("SELECT who FROM ticket_msgs WHERE ticket_id=?",[$t2])->fetchAll(PDO::FETCH_COLUMN);
$j=tk_json(App::one("SELECT * FROM tickets WHERE id=?",[$t1]),true); $ok=count(array_keys($b1,"bot"))===1&&!in_array("bot",$b2,true)&&count(array_keys($b2,"note"))===1&&end($j["msgs"])["name"]==="دستیار هوشمند 🤖";
if(!$ok){var_export([$b1,$b2]); exit(1);} echo "✓ kb tickets\n";' || { echo "::error::kb tickets"; exit 1; }
# فروشگاه آنلاین رایگان: تنظیم، صفحهٔ عمومی، سفارش ← پیش‌فاکتور، تلهٔ ربات
SFWS=$(php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/shop.php"; $u=App::one("SELECT * FROM users WHERE phone=?",["09123334444"]); $w=App::one("SELECT id FROM workspaces WHERE owner_id=? ORDER BY id",[$u["id"]]); echo (int)$w["id"];')
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/shop.php"; shop_put((int)$argv[1],[["products","sfp1",["id"=>"sfp1","name"=>"عسل طبیعی","price"=>250000,"unit"=>"شیشه","cat"=>"خوراکی"]],["products","sfp2",["id"=>"sfp2","name"=>"کالای بایگانی","price"=>1000,"arch"=>true]],["products","sfp3",["id"=>"sfp3","name"=>"بی‌قیمت","price"=>0]]]);' "$SFWS"
chk sf-save "http://127.0.0.1:$P/v1/store/front" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"on":true,"slug":"asal-shop","title":"عسل‌فروشی تست","about":"ارسال به سراسر کشور","phone":"02155555555"}'
chk sf-bad-slug "http://127.0.0.1:$P/v1/store/front" 400 'slug' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"on":true,"slug":"Admin!"}'
chk sf-get "http://127.0.0.1:$P/v1/store/front" 200 'asal-shop' "${H[@]}" -H "Authorization: Bearer $TOK"
chk sf-page "http://127.0.0.1:$P/s/asal-shop" 200 'عسل طبیعی'
grep -q 'کالای بایگانی\|بی‌قیمت' /tmp/body && { echo "::error::sf hidden items shown"; exit 1; }
chk sf-404 "http://127.0.0.1:$P/s/no-such-shop" 404 'پیدا نشد'
chk sf-order "http://127.0.0.1:$P/s/asal-shop/order" 200 '"ok":true' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"sfp1","q":2},{"id":"sfp2","q":1}],"name":"خریدار تست","mobile":"۰۹۱۲۷۷۷۸۸۹۹","address":"تهران"}'
chk sf-order-badmob "http://127.0.0.1:$P/s/asal-shop/order" 400 'موبایل' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"sfp1","q":1}],"name":"x y","mobile":"123"}'
chk sf-order-bot "http://127.0.0.1:$P/s/asal-shop/order" 200 '"no":""' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"sfp1","q":1}],"name":"bot","mobile":"09120000000","w":"x"}'
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/shop.php"; $I=array_values(array_filter(shop_docs((int)$argv[1],"invoices"),fn($i)=>($i["src"]??"")==="store")); $P=shop_docs((int)$argv[1],"parties");
$ok=count($I)===1&&$I[0]["type"]==="proforma"&&count($I[0]["items"])===1&&$I[0]["items"][0]["qty"]==2&&$I[0]["items"][0]["price"]==250000&&$I[0]["cust"]["phone"]==="09127778899"&&isset($P["sfc-9127778899"]);
if(!$ok){var_export($I); exit(1);} echo "✓ storefront order → proforma\n";' "$SFWS" || { echo "::error::storefront order"; exit 1; }
# منوی QR: نمایش، سفارش از میز، تأیید صندوق‌دار، قیمت از سرور، افزودنی
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/shop.php"; shop_put((int)$argv[1],[["services","qs1",["id"=>"qs1","name"=>"کاپوچینو","price"=>150000,"cat"=>"بار گرم","desc"=>"دو شات با شیر بخارداده"]],["services","qs2",["id"=>"qs2","name"=>"شات اضافه","price"=>30000,"mod"=>true]],["products","qp1",["id"=>"qp1","name"=>"آب معدنی","price"=>20000,"menu"=>true,"cat"=>"نوشیدنی آماده"]],["products","qp2",["id"=>"qp2","name"=>"شیر خام","price"=>0,"ing"=>true]]]);' "$SFWS"
php -r 'require "'"$A"'/bootstrap.php"; $u=App::one("SELECT id,ent_over FROM users WHERE phone=?",["09123334444"]); $o=json_decode((string)$u["ent_over"],true)?:[]; $o["add"]=array_values(array_unique(array_merge($o["add"]??[],["qr_menu","qr_pay"]))); App::q("UPDATE users SET ent_over=? WHERE id=?",[json_encode($o),$u["id"]]);'
chk qm-off "http://127.0.0.1:$P/m/asal-shop/3" 404 'پیدا نشد'
chk qm-mode1 "http://127.0.0.1:$P/v1/store/front" 200 '"murl"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"on":true,"slug":"asal-shop","title":"کافه تست","menu":1}'
chk qm-view "http://127.0.0.1:$P/m/asal-shop/3" 200 'دو شات با شیر'
grep -q 'شیر خام' /tmp/body && { echo "::error::qm ingredient shown"; exit 1; }
chk qm-noorder "http://127.0.0.1:$P/m/asal-shop/3/order" 400 'فعال نیست' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"qs1","q":1}]}'
chk qm-mode2 "http://127.0.0.1:$P/v1/store/front" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"on":true,"slug":"asal-shop","title":"کافه تست","menu":2}'
chk qm-order "http://127.0.0.1:$P/m/asal-shop/3/order" 200 '"ok":true' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"qs1","q":2,"note":"کم‌شکر","m":["qs2","qs1"]},{"id":"qp2","q":1},{"id":"qp1","q":1,"p":1}]}'
chk qm-pending "http://127.0.0.1:$P/v1/store/menu" 200 '"tbl":3' "${H[@]}" -H "Authorization: Bearer $TOK"
QMID=$(grep -o '"id":[0-9]*' /tmp/body | head -1 | cut -d: -f2)
php -r '$j=json_decode(file_get_contents("/tmp/body"),true); $o=$j["orders"][0]; $ok=count($o["items"])===2&&$o["items"][0]["p"]==150000&&count($o["items"][0]["m"])===1&&$o["items"][0]["note"]==="کم‌شکر"&&$o["items"][1]["p"]==20000&&$o["sum"]==2*180000+20000; if(!$ok){var_export($o);exit(1);} echo "✓ qm order prices\n";' || { echo "::error::qm prices"; exit 1; }
chk qm-accept "http://127.0.0.1:$P/v1/store/menu" 200 '"ok":true' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d "{\"id\":$QMID,\"st\":1}"
chk qm-empty "http://127.0.0.1:$P/v1/store/menu" 200 '"orders":\[\]' "${H[@]}" -H "Authorization: Bearer $TOK"
chk qm-status-bad "http://127.0.0.1:$P/m/asal-shop/3/order/$QMID?k=bad" 200 '"st":-1'
# منوی QR نسخهٔ جدید: هر حساب جدا، تم، پنهان کردن قلم، فایل، کلید درگاه که برنمی‌گردد
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/shop.php"; shop_put((int)$argv[1],[["services","qs3",["id"=>"qs3","name"=>"قلم مخفی","price"=>50000,"qrHide"=>true]]]);' "$SFWS"
chk qm2-save "http://127.0.0.1:$P/v1/menu" 200 '"murl"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"slug":"cafe-two","mode":2,"title":"کافه دو","theme":{"p":"dark","l":"cards","c1":"#112233","bad":"<x>"},"pay":{"gw":"zarinpal","key":"abcd-1234-efgh-5678","on":false}}'
chk qm2-get "http://127.0.0.1:$P/v1/menu" 200 '"slug":"cafe-two"' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'abcd-1234' /tmp/body && { echo "::error::gateway key leaked"; exit 1; }
grep -q '"has":true' /tmp/body || { echo "::error::gateway key not saved"; exit 1; }
chk qm2-page "http://127.0.0.1:$P/m/cafe-two/2" 200 '#112233'
grep -q 'قلم مخفی' /tmp/body && { echo "::error::qrHide item shown"; exit 1; }
grep -q 'کاپوچینو' /tmp/body || { echo "::error::qm2 items missing"; exit 1; }
PNG='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='
chk qm2-asset "http://127.0.0.1:$P/v1/menu/asset" 200 '"id"' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d "{\"b64\":\"$PNG\"}"
QAID=$(grep -o '"id":"[a-z0-9]*"' /tmp/body | head -1 | cut -d'"' -f4)
chk qm2-asset-get "http://127.0.0.1:$P/m-a/$QAID" 200 'PNG'
chk qm2-asset-bad "http://127.0.0.1:$P/v1/menu/asset" 400 'فقط عکس' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"b64":"PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg=="}'
chk qm2-order "http://127.0.0.1:$P/m/cafe-two/2/order" 200 '"ok":true' -X POST -H 'Content-Type: application/json' -d '{"items":[{"id":"qs1","q":1},{"id":"qs3","q":1}],"pay":1}'
grep -q '"pay"' /tmp/body && { echo "::error::pay started while off"; exit 1; }
chk qm2-pending "http://127.0.0.1:$P/v1/store/menu" 200 '"tbl":2' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'قلم مخفی' /tmp/body && { echo "::error::hidden item ordered"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; $u=App::one("SELECT id,ent_over FROM users WHERE phone=?",["09123334444"]); $o=json_decode((string)$u["ent_over"],true)?:[]; $o["add"]=array_values(array_diff($o["add"]??[],["qr_pay"])); $o["del"]=["qr_pay"]; App::q("UPDATE users SET ent_over=? WHERE id=?",[json_encode($o),$u["id"]]); @unlink("'"$A"'/storage/menu-cache/e".$u["id"].".json");'
chk qm2-plan "http://127.0.0.1:$P/v1/menu" 403 'پلن' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"slug":"cafe-two","mode":2,"pay":{"gw":"zarinpal","on":true}}'
chk ws-pull1 "http://127.0.0.1:$P/v1/sync/pull?ws=$WSN&since=0" 200 '"ch"' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'acct2inv' /tmp/body && { echo "::error::account 2 data leaked into account 1"; exit 1; } || true
# خواندن کامل یک بخش (گزارش روی دستگاه کاری): صفحه‌بندی و جدا بودن حساب‌ها
chk ws-col2 "http://127.0.0.1:$P/v1/sync/col?ws=$WS2&col=invoices" 200 'acct2inv' "${H[@]}" -H "Authorization: Bearer $TOK"
chk ws-col1 "http://127.0.0.1:$P/v1/sync/col?ws=$WSN&col=invoices&after=acct" 200 '"more":false' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'acct2inv' /tmp/body && { echo "::error::col: account 2 data in account 1"; exit 1; } || true
chk ws-colbad "http://127.0.0.1:$P/v1/sync/col?ws=$WSN&col=in-v" 400 'bad' "${H[@]}" -H "Authorization: Bearer $TOK"
echo "✓ full collection read"
# سرور اختصاصی شرکت (حالت سازمانی، پروتکل سرور شبکه)
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P/lan/ping")" = 404 ] || { echo "::error::company mode must be off by default"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; require "'"$A"'/lib/company.php"; setting_set("co_mode","1"); setting_set("co_name","شرکت تست");
  $e=co_user_save(["user"=>"boss","name"=>"مدیر","pass"=>"secret1","admin"=>1]); $e.=co_user_save(["user"=>"cash","name"=>"صندوق","pass"=>"secret2","own"=>1,"p"=>["invoices"=>["v","a"]]]); exit($e===""?0:1);' || { echo "::error::co users"; exit 1; }
curl -s "http://127.0.0.1:$P/lan/ping" | grep -q 'tazmin-lan' || { echo "::error::co ping"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST --data-binary $'boss\nwrong' "http://127.0.0.1:$P/lan/login")" = 403 ] || { echo "::error::co bad pass"; exit 1; }
BT=$(curl -s -X POST --data-binary $'boss\nsecret1' "http://127.0.0.1:$P/lan/login" | cut -f2); CT=$(curl -s -X POST --data-binary $'Cash\nsecret2' "http://127.0.0.1:$P/lan/login" | cut -f2)
[ ${#BT} = 40 ] && [ ${#CT} = 40 ] || { echo "::error::co login"; exit 1; }
curl -s -X POST -H "Authorization: Bearer $BT" --data-binary $'invoices\tci1\t{"id":"ci1","type":"sale","number":"1"}\nparties\tcp1\t{"id":"cp1","name":"x"}' "http://127.0.0.1:$P/lan/push" | head -1 | grep -q $'\t2$' || { echo "::error::co admin push"; exit 1; }
R=$(curl -s -X POST -H "Authorization: Bearer $CT" --data-binary $'invoices\tci2\t{"id":"ci2","type":"sale"}\ninvoices\tci1\t{"id":"ci1","type":"sale","number":"9"}\nparties\tcp1\t-' "http://127.0.0.1:$P/lan/push")
echo "$R" | head -1 | grep -q $'\t1$' && [ "$(echo "$R" | grep -c '^rej')" = 2 ] || { echo "::error::co perms ($R)"; exit 1; }
curl -s -H "Authorization: Bearer $CT" "http://127.0.0.1:$P/lan/pull?since=0" > /tmp/copull; grep -q 'ci2' /tmp/copull && ! grep -q $'\tci1\t' /tmp/copull && grep -q 'cp1' /tmp/copull || { echo "::error::co own-only pull"; exit 1; }
curl -s -H "Authorization: Bearer $BT" "http://127.0.0.1:$P/lan/pull?since=0" | grep -c $'\tinvoices\t' | grep -qx 2 || { echo "::error::co admin pull"; exit 1; }
curl -s -X POST -H "Authorization: Bearer $BT" --data-binary 'abc.def-ghi' "http://127.0.0.1:$P/lan/lic" | grep -qx ok && curl -s -H "Authorization: Bearer $CT" "http://127.0.0.1:$P/lan/lic" | grep -qx 'abc.def-ghi' || { echo "::error::co lic"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Authorization: Bearer $CT" --data-binary 'x' "http://127.0.0.1:$P/lan/lic")" = 403 ] || { echo "::error::co lic by member"; exit 1; }
curl -s -X POST -H "Authorization: Bearer $CT" "http://127.0.0.1:$P/lan/logout" >/dev/null; [ "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $CT" "http://127.0.0.1:$P/lan/me")" = 401 ] || { echo "::error::co logout"; exit 1; }
# صفحهٔ مدیریت شرکت (/co/) و دستور خط فرمان
printf 'secret9\n' | php "$A/company_cli.php" init webadm | grep -qx ok || { echo "::error::co cli init"; exit 1; }
php "$A/company_cli.php" status | grep -q '^on' || { echo "::error::co cli status"; exit 1; }
J=/tmp/cojar; rm -f $J
[ "$(curl -s -o /dev/null -w '%{http_code}' -c $J -X POST -d 'a=login&user=webadm&pass=bad' "http://127.0.0.1:$P/co/")" = 200 ] && ! grep -q tzco $J || { echo "::error::co web bad login"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' -c $J -X POST -d 'a=login&user=webadm&pass=secret9' "http://127.0.0.1:$P/co/")" = 303 ] || { echo "::error::co web login"; exit 1; }
curl -s -b $J "http://127.0.0.1:$P/co/" > /tmp/coweb; grep -q 'cash' /tmp/coweb || { echo "::error::co web page"; exit 1; }
CSRF=$(grep -o 'name="csrf" value="[a-f0-9]*"' /tmp/coweb | head -1 | sed 's/.*value="//;s/"//')
curl -s -b $J -X POST -d "a=user&csrf=$CSRF&user=web2&name=x&pass=secret3&active=1&p[parties][]=v" "http://127.0.0.1:$P/co/" > /tmp/coadd; grep -q 'کاربر ذخیره شد' /tmp/coadd || { echo "::error::co web add user (csrf ${#CSRF})"; sed 's/<[^>]*>/ /g' /tmp/coadd | tr -s ' \n' | head -c 600; echo; tail -20 /tmp/php-api.log; exit 1; }
curl -s -b $J -X POST -d "a=user&user=web3&pass=secret3" "http://127.0.0.1:$P/co/" | grep -q 'نامعتبر' || { echo "::error::co web csrf"; exit 1; }
curl -s -b $J "http://127.0.0.1:$P/co/export" | php -r '$j=json_decode(stream_get_contents(STDIN),true); exit(is_array($j)&&count($j["docs"])>=2?0:1);' || { echo "::error::co web export"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P/co/export")" = 200 ] && ! curl -s "http://127.0.0.1:$P/co/export" | grep -q '"docs"' || { echo "::error::co export without login"; exit 1; }
# صندوق سبک: فاکتورهای دیگران نمی‌آید، اطلاعات پایه می‌آید
WT=$(curl -s -X POST --data-binary $'web2\nsecret3' "http://127.0.0.1:$P/lan/login" | cut -f2)
curl -s -H "Authorization: Bearer $WT" "http://127.0.0.1:$P/lan/pull?since=0&lite=1" > /tmp/colite; grep -q $'\tcp1\t' /tmp/colite && ! grep -q $'\tinvoices\t' /tmp/colite || { echo "::error::co lite pull"; exit 1; }
curl -s -H "Authorization: Bearer $WT" "http://127.0.0.1:$P/lan/pull?since=0" | grep -q $'\tinvoices\t' || { echo "::error::co full pull"; exit 1; }
chk ws-lite "http://127.0.0.1:$P/v1/sync/pull?ws=$WSN&since=0&lite=1" 200 '"ch"' "${H[@]}" -H "Authorization: Bearer $TOK"
# اتصال فروشگاه ووکامرس: جفت شدن، کاتالوگ، بررسی زنده، سفارش (بی‌تکرار)، لغو، امضای نادرست
SG(){ php -r 'echo hash_hmac("sha256", $argv[1]."\n".$argv[2]."\n".$argv[3]."\n".$argv[4], $argv[5]);' "$1" "$2" "$3" "$4" "$5"; }
SC=$(curl -s "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"name":"فروشگاه تست"}' "http://127.0.0.1:$P/v1/shop/pair" | php -r '$j=json_decode(stream_get_contents(STDIN),true);echo $j["code"]??"";')
[ ${#SC} = 8 ] || { echo "::error::shop pair"; curl -s -H "Authorization: Bearer $TOK" -X POST -H "Content-Type: application/json" -d "{\"ws\":$WSN}" "http://127.0.0.1:$P/v1/shop/pair"; tail -5 /tmp/php-api.log; exit 1; }
curl -s -X POST -H 'Content-Type: application/json' -d '{"code":"'"$SC"'","url":"https://shop.example.com","name":"x"}' "http://127.0.0.1:$P/v1/shop/connect" > /tmp/shc
SID=$(php -r '$j=json_decode(file_get_contents("/tmp/shc"),true);echo $j["site"]??"";'); SSEC=$(php -r '$j=json_decode(file_get_contents("/tmp/shc"),true);echo $j["secret"]??"";')
[ -n "$SID" ] && [ ${#SSEC} = 64 ] || { echo "::error::shop connect $(cat /tmp/shc)"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"code":"'"$SC"'","url":"https://x.com"}' "http://127.0.0.1:$P/v1/shop/connect")" = 403 ] || { echo "::error::shop code reuse"; exit 1; }
chk shop-push "http://127.0.0.1:$P/v1/sync/push" 200 '"n":2' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"ws":'"$WSN"',"wp":'"$WSW"',"ch":[{"c":"products","i":"sp1","d":{"id":"sp1","code":"SKU1","name":"شیر","price":1000,"unit":"عدد","stock0":0}},{"c":"_","i":"stocksnap","d":{"at":1,"m":{"sp1":5}}}]}'
SREQ(){ local m=$1 pth=$2 body=$3 ts; ts=$(date +%s); curl -s -X "$m" -H "X-DT-Site: $SID" -H "X-DT-Ts: $ts" -H "X-DT-Sig: $(SG "$ts" "$m" "$pth" "$body" "$SSEC")" -H 'Content-Type: application/json' ${body:+--data-binary "$body"} "http://127.0.0.1:$P$pth"; }
SREQ GET /v1/shop/catalog "" | grep -q '"sku":"SKU1".*"stock":5' || { echo "::error::shop catalog"; exit 1; }
SREQ POST /v1/shop/check '{"items":[{"sku":"SKU1","qty":6,"price":1000}]}' | grep -q '"ok":false' || { echo "::error::shop check stock"; exit 1; }
SREQ POST /v1/shop/check '{"items":[{"sku":"SKU1","qty":2,"price":1000}]}' | grep -q '^{"ok":true' || { echo "::error::shop check ok"; exit 1; }
ORD='{"order":{"id":"501","number":"1501","status":"processing","customer":{"name":"علی","phone":"09120001122","address":"تهران"},"items":[{"sku":"SKU1","name":"شیر","qty":2,"price":1000},{"sku":"NOPE","name":"کالای ناشناس","qty":1,"price":500}],"shipping":300,"discount":100,"payment":{"amount":2700,"gateway":"زرین‌پال","ref":"A1"}}}'
SREQ POST /v1/shop/order "$ORD" | grep -q '"invoice":"سایت-1501"' || { echo "::error::shop order"; exit 1; }
SREQ POST /v1/shop/order "$ORD" | grep -q '"dup":true' || { echo "::error::shop order dup"; exit 1; }
curl -s "${H[@]}" -H "Authorization: Bearer $TOK" "http://127.0.0.1:$P/v1/sync/pull?ws=$WSN&since=0" > /tmp/shpull
php -r '$j=json_decode(file_get_contents("/tmp/shpull"),true); $inv=null;$pt=null; foreach($j["ch"] as $c){ if($c["c"]==="invoices"&&str_starts_with($c["i"],"wc")) $inv=$c["d"]; if($c["c"]==="parties"&&str_starts_with($c["i"],"wcc")) $pt=$c["d"]; }
  exit($inv && $pt && $inv["partyId"]===$pt["id"] && $inv["items"][0]["refId"]==="sp1" && $inv["items"][1]["kind"]==="s" && $inv["payments"][0]["amount"]===2700 && $inv["shipping"]===300 ? 0 : 1);' || { echo "::error::shop invoice content"; exit 1; }
RF='{"id":"501","refund":{"rid":"77","amount":1200,"reason":"معیوب","items":[{"sku":"SKU1","name":"شیر","qty":1,"price":1000}],"at":'"$(date +%s)"'}}'
SREQ POST /v1/shop/refund "$RF" | grep -q '"ok":true,"no"' || { echo "::error::shop refund"; SREQ POST /v1/shop/refund "$RF"; exit 1; }
SREQ POST /v1/shop/refund "$RF" | grep -q '"dup":true' || { echo "::error::shop refund dup"; exit 1; }
curl -s "${H[@]}" -H "Authorization: Bearer $TOK" "http://127.0.0.1:$P/v1/sync/pull?ws=$WSN&since=0" > /tmp/shpull2
php -r '$j=json_decode(file_get_contents("/tmp/shpull2"),true); $r=null;$m=null; foreach($j["ch"] as $c){ if($c["c"]==="returns"&&$c["i"]==="wcr'"$SID"'-77") $r=$c["d"]; if($c["c"]==="moves"&&str_starts_with($c["i"],"wcm")) $m=$c["d"]; }
  exit($r && $m && $r["t"]==="sale" && count($r["items"])===2 && $r["items"][0]["pid"]==="sp1" && $r["items"][0]["row"]===0 && $r["items"][1]["price"]===200 && $r["refund"]===1200 && $m["qty"]==1 && $m["retId"]===$r["id"] ? 0 : 1);' || { echo "::error::shop refund content"; exit 1; }
echo "✓ shop partial refund → return + stock move"
SREQ POST /v1/shop/status '{"id":"501","status":"cancelled"}' | grep -q '"void":true' || { echo "::error::shop cancel"; exit 1; }
TS=$(date +%s); [ "$(curl -s -o /dev/null -w '%{http_code}' -H "X-DT-Site: $SID" -H "X-DT-Ts: $TS" -H "X-DT-Sig: $(SG "$TS" GET /v1/shop/catalog "" wrongsecret)" "http://127.0.0.1:$P/v1/shop/catalog")" = 401 ] || { echo "::error::shop bad sig"; exit 1; }
chk shop-sites "http://127.0.0.1:$P/v1/shop/sites?ws=$WSN" 200 '"status":"on"' "${H[@]}" -H "Authorization: Bearer $TOK"
echo "✓ woocommerce shop link (pair, catalog, live check, order→invoice, cancel)"
php -r 'require "'"$A"'/bootstrap.php"; setting_set("co_mode","");'
echo "✓ company server (users, permissions, own-only, license)"
chk ws-open-old "http://127.0.0.1:$P/v1/sync/open" 200 "\"ws\":$WSN" "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"name":""}'
# خواندن هوشمند فاکتور: بدون کلید ← 503 (برنامه خودکار روش قبلی را می‌رود)
chk ocr-novis "http://127.0.0.1:$P/v1/ocr/invoice" 503 'novis' "${H[@]}" -H "Authorization: Bearer $TOK" -X POST -H 'Content-Type: application/json' -d '{"img":"AAAA"}'
chk ai-cfg-vis "http://127.0.0.1:$P/v1/ai/cfg" 200 '"vis":false' "${H[@]}" -H "Authorization: Bearer $TOK"
php -r 'require "'"$A"'/bootstrap.php"; $o=vis_clean(["date"=>"۱۴۰۵/۰۸/۲۱","currency"=>"rial","items"=>[["name"=>"دزدگیر قرمز اسا","qty"=>"۲","unit_price"=>"۱۳۶,۰۰۰,۰۰۰","total"=>"272000000"],["name"=>"","qty"=>0,"unit_price"=>0,"total"=>0]],"total"=>"401,550,000"]); exit($o["date"]==="1405/08/21"&&count($o["items"])===1&&$o["items"][0]["unit_price"]==136000000.0&&$o["items"][0]["qty"]==2.0&&$o["total"]==401550000.0&&$o["currency"]==="rial"?0:1);' || { echo "::error::vis_clean"; exit 1; }
echo "✓ vision clean"
# پشتیبان ابری با نام حساب‌ها
php -r 'require "'"$A"'/bootstrap.php"; App::q("UPDATE users SET ent_over=? WHERE phone=?",[json_encode(["add"=>["multi_device","cloud_backup"]]),"09123334444"]);'
printf 'TZTB-test-blob' > /tmp/bkblob; BS=$(sha256sum /tmp/bkblob | cut -d' ' -f1)
chk bk-acct "http://127.0.0.1:$P/v1/backup?kind=manual&sha256=$BS&appver=t&acct_name=%D8%AA%D8%B6%D9%85%DB%8C%D9%86%20%D8%B4%D8%A8%DA%A9%D9%87" 200 '"id"' "${H[@]}" -H "Authorization: Bearer $TOK" -H 'Content-Type: application/octet-stream' --data-binary @/tmp/bkblob
chk bk-list "http://127.0.0.1:$P/v1/backups" 200 'acct_name' "${H[@]}" -H "Authorization: Bearer $TOK"
grep -q 'تضمین شبکه' /tmp/body || php -r '$j=json_decode(file_get_contents("/tmp/body"),true); exit(($j["list"][0]["acct_name"]??"")==="تضمین شبکه"?0:1);' || { echo "::error::backup acct_name missing"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; setting_set("enforce_plans","1");'
chk admin:wipes "http://127.0.0.1:$Q/?p=wipes" 200 '09123334444' -H "Cookie: __Host-tzadm=$SK"
php -r 'require "'"$A"'/bootstrap.php"; $w=App::one("SELECT * FROM wipe_log ORDER BY id DESC"); $c=json_decode($w["counts"],true); $f=hold_dir()."/".($c["hold"]??"");
 if (!is_file($f)) { echo "::error::hold file missing\n"; exit(1); } if (!in_array(($c["hold"]??""), array_column(hold_list("hold_q"),"name"), true)) { echo "::error::hold not queued\n"; exit(1); }
 $u0=App::one("SELECT biz_name FROM users WHERE id=?",[$w["user_id"]]); if (trim((string)$u0["biz_name"])!=="") { echo "::error::profile not wiped\n"; exit(1); }
 if (hold_restore($c["hold"]) < 0) { echo "::error::hold restore failed\n"; exit(1); } $u1=App::one("SELECT first_name FROM users WHERE id=?",[$w["user_id"]]); echo "✓ hidden hold + restore (profile: ".$u1["first_name"].")\n";' || exit 1
grep -q 'سرور دوم' /tmp/body && { echo "::error::second server mentioned to customer"; exit 1; } || true
# هاست‌های کمکی: جفت شدن، ارسال، نگهبان؛ هیچ نشانی ساده‌ای ذخیره نشود
HT=$(mktemp -d); for h in 1 2; do mkdir -p $HT/h$h/public_html/abcdefgh1234$h; done
cp "$S/hosts/r/index.php" $HT/h1/public_html/abcdefgh12341/; cp "$S/hosts/m/index.php" $HT/h2/public_html/abcdefgh12342/
php -S 127.0.0.1:8095 -t $HT/h1/public_html >/dev/null 2>&1 & R1=$!; php -S 127.0.0.1:8096 -t $HT/h2/public_html >/dev/null 2>&1 & R2=$!; sleep 1
printf 'http://127.0.0.1:8095\nabcdefgh12341\n' | TZ_HOSTS_TEST=1 php "$A/hosts.php" backup >/dev/null || { echo "::error::backup host pair"; exit 1; }
printf 'http://127.0.0.1:8096\nabcdefgh12342\n\n' | TZ_HOSTS_TEST=1 php "$A/hosts.php" monitor >/dev/null || { echo "::error::monitor host pair"; exit 1; }
php "$A/cron.php" offsite-now >/dev/null || { echo "::error::offsite send"; exit 1; }
TZ_HOSTS_TEST=1 php "$A/hosts.php" relink > /tmp/hrl.txt || { echo "::error::hosts relink"; cat /tmp/hrl.txt; exit 1; }; grep -q 'هاست ذخیره دوباره' /tmp/hrl.txt && grep -q 'نگهبان دوباره' /tmp/hrl.txt || { echo "::error::hosts relink msg"; cat /tmp/hrl.txt; exit 1; }
php "$A/hosts.php" status > /tmp/hst.txt; grep -q 'نسخهٔ کامل سرور: [1-9]' /tmp/hst.txt || { echo "::error::host status"; cat /tmp/hst.txt; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:8095/abcdefgh12341/?a=ping')" = 404 ] || { echo "::error::receiver not hidden"; exit 1; }
grep -rqs '127.0.0.1:809' "$A/storage" $HT/h1/.cache $HT/h2/.cache && { echo "::error::host address stored in plain text"; exit 1; }
kill $R1 $R2 2>/dev/null; echo "✓ hidden helper hosts"
# بات مدیر: گزارش‌ها ساخته شوند و غریبه‌ها هیچ جوابی نگیرند
php -r 'require "'"$A"'/bootstrap.php"; setting_set("bale_admin_chat","777"); setting_set("bale_admin_token", seal("123456:ABCDEFGHIJKLMNOPQRSTUVWXYZ"));
 foreach (["abot_server","abot_users","abot_sales","abot_tickets","abot_hosts","abot_wipes","abot_security"] as $f) { $x=$f(); if (!is_string($x) || mb_strlen($x)<10) { echo "::error::$f\n"; exit(1);} }
 if (!str_contains(abot_user("0912"), "0") && !str_contains(abot_user("0912"), "پیدا")) { echo "::error::abot_user\n"; exit(1); }
 $t0=microtime(true); abot_handle(["message"=>["chat"=>["id"=>999,"type"=>"private"],"text"=>"📊 وضعیت سرور"]]); if (microtime(true)-$t0>1) { echo "::error::stranger got processed\n"; exit(1); }
 echo "✓ admin bot reports + strangers ignored\n";' || exit 1
chk abot-wrong "http://127.0.0.1:$P/v1/bot/adm/wrongsecret" 200 'ok' "${H[@]}" -X POST -H 'Content-Type: application/json' -d '{"message":{"chat":{"id":777},"text":"x"}}'
# دفترچهٔ آدرس امضاشده
HBT=$(curl -s "http://127.0.0.1:$P/v1/app/hosts" "${H[@]}" | php -r '$j=json_decode(stream_get_contents(STDIN),true); echo $j["t"]??"";')
[ -n "$HBT" ] || { echo "::error::hosts token"; exit 1; }
php -r '[$b,$s]=explode(".",$argv[1]); $d=fn($x)=>base64_decode(strtr($x,"-_","+/")); $k=openssl_pkey_get_public(file_get_contents($argv[2])); $j=json_decode($d($b),true);
 if (openssl_verify($b,$d($s),$k,OPENSSL_ALGO_SHA256)!==1 || ($j["k"]??"")!=="hosts" || empty($j["d"])) { echo "::error::hosts signature\n"; exit(1); }' "$HBT" "$(dirname "$0")/license_public.pem" || exit 1
php -r 'require "'"$A"'/bootstrap.php"; require_once "'"$A"'/lib/move.php"; $ob=(string)(App::one("SELECT v FROM app_settings WHERE k=?",["bot_base"])["v"]??""); $e=move_book("newdomain.ir"); $h=hb_get(); if ($e!=="" || $h["d"][0]!=="newdomain.ir" || !in_array("tazmintaraz.ir",$h["d"],true)) { echo "::error::move book\n"; exit(1); } $r=move_rehook("https://api.newdomain.ir"); if ((App::one("SELECT v FROM app_settings WHERE k=?",["bot_base"])["v"]??"")!=="https://api.newdomain.ir") { echo "::error::move rehook\n"; exit(1); } setting_set("hosts_book",""); setting_set("bot_base",$ob); echo "✓ signed hosts book + move\n";' || exit 1
php -r 'require "'"$A"'/bootstrap.php"; require_once "'"$A"'/lib/hostsbook.php"; setting_set("mv_daftar1",""); setting_set("hosts_book",json_encode(["d"=>["tazmintaraz.ir","tazminhesabdari.ir"],"iat"=>1767225600])); setting_set("seller_site","tazmintaraz.ir"); $t=hb_token(); $h=hb_get(); if ($t==="" || $h["d"][0]!=="daftartaraz.ir" || !in_array("tazmintaraz.ir",$h["d"],true) || App::one("SELECT v FROM app_settings WHERE k=?",["seller_site"])["v"]!=="daftartaraz.ir") { echo "::error::daftar migrate\n"; exit(1); } $i=$h["iat"]; hb_token(); if (hb_get()["iat"]!==$i) { echo "::error::daftar migrate twice\n"; exit(1); } setting_set("hosts_book",""); echo "✓ new brand domain first in hosts book\n";' || exit 1
# تست بار: ورود امضاشدهٔ کاربر ساختگی، همگام‌سازی، توقف و پاک‌سازی
lts(){ TS=$(date +%s); printf '%s' "$(printf '%s|%s' "$1" "$TS" | openssl dgst -sha256 -hmac "$DK" -r | cut -d' ' -f1) $TS"; }
read LS LT <<<"$(lts 'lt|7|10')"
LTOK=$(curl -s -X POST "http://127.0.0.1:$P/v1/lt/login" "${H[@]}" -H 'Content-Type: application/json' -d "{\"n\":7,\"min\":10,\"ts\":$LT,\"sig\":\"$LS\"}" | php -r '$j=json_decode(stream_get_contents(STDIN),true); echo $j["token"]??"";')
[ -n "$LTOK" ] || { echo "::error::lt login"; exit 1; }
read BS BT <<<"$(lts 'lt|7|10')"; [ "$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$P/v1/lt/login" "${H[@]}" -H 'Content-Type: application/json' -d "{\"n\":7,\"min\":10,\"ts\":$BT,\"sig\":\"00$BS\"}")" = 403 ] || { echo "::error::lt bad sig accepted"; exit 1; }
LOR=$(curl -s -X POST "http://127.0.0.1:$P/v1/sync/open" "${H[@]}" -H "Authorization: Bearer $LTOK" -d '{}'); LWS=$(printf '%s' "$LOR" | php -r '$j=json_decode(stream_get_contents(STDIN),true); echo (int)($j["own"]["ws"]??0);')
[ "$LWS" -gt 0 ] || { echo "$LOR" | head -c 300; echo "::error::lt sync open"; exit 1; }
curl -s -X POST "http://127.0.0.1:$P/v1/sync/push" "${H[@]}" -H "Authorization: Bearer $LTOK" -d "{\"ws\":$LWS,\"ch\":[{\"c\":\"invoices\",\"i\":\"lt1\",\"d\":{\"id\":\"lt1\",\"total\":5}}]}" | grep -q '"n":1' || { echo "::error::lt push"; exit 1; }
curl -s "http://127.0.0.1:$P/v1/sync/pull?ws=$LWS&since=0" "${H[@]}" -H "Authorization: Bearer $LTOK" | grep -q 'lt1' || { echo "::error::lt pull"; exit 1; }
read SS ST2 <<<"$(lts 'lts')"; curl -s -X POST "http://127.0.0.1:$P/v1/lt/stop" "${H[@]}" -H 'Content-Type: application/json' -d "{\"ts\":$ST2,\"sig\":\"$SS\"}" | grep -q '"users":1' || { echo "::error::lt stop/cleanup"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P/v1/sync/pull?ws=$LWS&since=0" "${H[@]}" -H "Authorization: Bearer $LTOK")" != 200 ] || { echo "::error::lt user still works after stop"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; if (App::one("SELECT id FROM users WHERE phone LIKE \"lt%\"")) { echo "::error::lt users left\n"; exit(1); } echo "✓ load test mode (signed login, sync, stop + cleanup)\n";' || exit 1
# پشتیبان رمزشده در بله + بازیابی کامل (با بلهٔ ساختگی)
MB=$(dirname "$0")/mock/bale.php; rm -rf "$(php -r 'echo sys_get_temp_dir();')/mockbale"
php -S 127.0.0.1:8099 "$MB" >/dev/null 2>&1 & RM=$!; sleep 1; export TZ_BALE_API=http://127.0.0.1:8099
KEY=$(php "$A/hosts.php" bk-key | grep -o ')  [A-Za-z0-9+/=]*' | sed 's/)  //' | tr -d '\n')
php -r 'require "'"$A"'/bootstrap.php"; setting_set("bale_admin_chat","777"); setting_set("bale_admin_token", seal("123456:ABCDEFGHIJKLMNOPQRSTUVWXYZ")); App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (9,\"inv\",\"bk1\",\"D1\",1,1,0,?)",[time()]);'
php "$A/cron.php" balebk | grep -q '"kind":"M"' || { echo "::error::bale backup M"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (9,\"inv\",\"bk2\",\"D2\",2,1,0,?)",[time()+5]);'; sleep 1
php "$A/cron.php" balebk H | grep -q '"kind":"H"' || { echo "::error::bale backup H"; exit 1; }
CODE=$(php -r 'require "'"$A"'/bootstrap.php"; require_once "'"$A"'/lib/balebk.php"; echo bk_state()["code"];')
php -r 'require "'"$A"'/bootstrap.php"; App::q("DELETE FROM ws_docs WHERE ws_id=9");'
KH=""; [ -f "$A/keys/license_private.pem" ] && { KH=$(sha256sum "$A/keys/license_private.pem" | cut -c1-64); mv "$A/keys/license_private.pem" /tmp/lk.bak; }
printf '%s\n%s\n%s\n' "123456:ABCDEFGHIJKLMNOPQRSTUVWXYZ" "$CODE" "$KEY" | php "$A/restore_bale.php" >/dev/null || { echo "::error::bale restore"; exit 1; }
[ -z "$KH" ] || [ "$(sha256sum "$A/keys/license_private.pem" 2>/dev/null | cut -c1-64)" = "$KH" ] || { echo "::error::license key not restored from backup"; exit 1; }
[ "$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM ws_docs WHERE ws_id=9")["c"];')" = 2 ] || { echo "::error::bale restore incomplete"; exit 1; }
printf '%s\n%s\n%s\n' "123456:ABCDEFGHIJKLMNOPQRSTUVWXYZ" "$CODE" "AAAA$KEY" | php "$A/restore_bale.php" >/dev/null 2>&1 && { echo "::error::wrong key accepted"; exit 1; }
kill $RM 2>/dev/null; unset TZ_BALE_API; echo "✓ bale backup + full restore (with signing key)"
# هر ۵ دقیقه به هاست ذخیره + بازیابی تازه‌ترین تغییرات از آن‌جا
cp "$S/hosts/r/index.php" $HT/h1/public_html/abcdefgh12341/index.php
php -S 127.0.0.1:8095 -t $HT/h1/public_html >/dev/null 2>&1 & R1=$!; sleep 1
php "$A/cron.php" hostsync | grep -q '"kind":"full"' || { echo "::error::hostsync full"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (9,\"inv\",\"bk3\",\"D3\",3,1,0,?)",[time()+5]);'; sleep 2
php "$A/cron.php" hostsync | grep -q '"kind":"inc"' || { echo "::error::hostsync inc"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("DELETE FROM ws_docs WHERE ws_id=9");'; echo 0 > "$A/storage/restored_at"
printf '\n\n%s\n' "$KEY" | php "$A/restore_bale.php" host >/dev/null || { echo "::error::host restore"; exit 1; }
[ "$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM ws_docs WHERE ws_id=9")["c"];')" = 3 ] || { echo "::error::host restore incomplete"; exit 1; }
kill $R1 2>/dev/null; echo "✓ 5-minute host sync + restore"
# آزمایش بدون تغییر (tazmin-backup-test)
php -S 127.0.0.1:8099 "$MB" >/dev/null 2>&1 & RM=$!; sleep 1; export TZ_BALE_API=http://127.0.0.1:8099
php -S 127.0.0.1:8095 -t $HT/h1/public_html >/dev/null 2>&1 & R1=$!; sleep 1
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (9,\"inv\",\"bk4\",\"D4\",4,1,0,?)",[time()]);'
OUT=$(printf '\n\n%s\n' "$KEY" | php "$A/restore_bale.php" verify 2>&1) || { echo "$OUT"; echo "::error::backup verify"; exit 1; }
echo "$OUT" | grep -q "آزمایش کامل قبول شد" || { echo "$OUT"; echo "::error::verify msg"; exit 1; }
[ "$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM ws_docs WHERE ws_id=9")["c"];')" = 4 ] || { echo "::error::verify changed data"; exit 1; }
printf '\n\n%s\n' "AAAA$KEY" | php "$A/restore_bale.php" verify >/dev/null 2>&1 && { echo "::error::verify wrong key"; exit 1; }
K12="1) ${KEY:0:22}|2) ${KEY:22:22}"
printf '\n\n%s\n' "$K12" | php "$A/restore_bale.php" verify >/dev/null 2>&1 || { echo "::error::verify key pieces"; exit 1; }
KT=$(php -r '$k=$argv[1]; $m=["l"=>"1","I"=>"l","1"=>"I","O"=>"0","0"=>"O","S"=>"5","5"=>"S","B"=>"8","8"=>"B","Z"=>"2","2"=>"Z","c"=>"C","C"=>"c","k"=>"K","K"=>"k","x"=>"X","X"=>"x"]; $n=0; for($i=0;$i<43&&$n<2;$i++) if(isset($m[$k[$i]])){$k[$i]=$m[$k[$i]];$n++;} echo substr($k,0,22),"|",substr($k,22,22);' "$KEY")
OUT=$(printf '\n\n%s\n' "$KT" | php "$A/restore_bale.php" verify 2>&1) || { echo "$OUT"; echo "::error::verify typo fix"; exit 1; }
echo "$OUT" | grep -q "خودکار درست شد" || { echo "$OUT" | head -3; echo "::error::typo not detected"; }
kill $R1 $RM 2>/dev/null; unset TZ_BALE_API; echo "✓ backup test (no changes)"
# بستهٔ کامل دو بار در روز + لینک مستقیم + بازیابی از فایل‌ها
cnt(){ php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM ws_docs WHERE ws_id=9")["c"];'; }
php "$A/cron.php" pkg quiet | grep -q '"ok":true' || { echo "::error::pkg build"; exit 1; }
SEC=$(php -r 'require "'"$A"'/bootstrap.php"; require_once "'"$A"'/lib/balebk.php"; echo pkg_secret();')
curl -s "http://127.0.0.1:$P/v1/bkdl/$SEC/list" | grep -q 'tazmin-backup-' || { echo "::error::pkg list"; exit 1; }
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P/v1/bkdl/0000$SEC")" = 404 ] || { echo "::error::pkg wrong secret"; exit 1; }
PD=$(mktemp -d); curl -s -o "$PD/x.zip" -D "$PD/h" "http://127.0.0.1:$P/v1/bkdl/$SEC"; grep -qi 'filename="tazmin-backup-' "$PD/h" || { echo "::error::pkg download"; exit 1; }
mv "$PD/x.zip" "$PD/$(grep -oi 'tazmin-backup-[0-9-]*\.zip' "$PD/h" | head -1)"; unzip -l "$PD"/tazmin-backup-*.zip | grep -q '2-data/data.tzp' || { echo "::error::pkg layout"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("DELETE FROM ws_docs WHERE ws_id=9");'
printf '\n\n%s\n' "$K12" | php "$A/restore_bale.php" files "$PD" >/tmp/rf.log 2>&1 || { cat /tmp/rf.log; echo "::error::restore files (pkg)"; exit 1; }
[ "$(cnt)" = 4 ] || { cat /tmp/rf.log; echo "::error::restore files (pkg) incomplete $(cnt)"; exit 1; }
NB="$(php -r 'echo sys_get_temp_dir();')/mockbale/named"; ls "$NB"/tz-M-cust-*.tzp >/dev/null 2>&1 || { echo "::error::mock named"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; App::q("DELETE FROM ws_docs WHERE ws_id=9");'
printf '\n\n%s\n' "$K12" | php "$A/restore_bale.php" files "$NB" >/tmp/rf2.log 2>&1 || { cat /tmp/rf2.log; echo "::error::restore files (bale)"; exit 1; }
[ "$(cnt)" -ge 2 ] || { cat /tmp/rf2.log; echo "::error::restore files (bale) incomplete $(cnt)"; exit 1; }
echo "✓ twice-daily package + direct link + restore from files"
# بدون بله: اتصال دوباره به هاست ذخیره روی «سرور تازه» با اثبات کلید و بازیابی
php -S 127.0.0.1:8095 -t $HT/h1/public_html >/dev/null 2>&1 & R1=$!; sleep 1
php -r 'require "'"$A"'/bootstrap.php"; App::q("INSERT INTO ws_docs (ws_id,col,rid,data,rev,by_user,deleted,updated) VALUES (9,\"inv\",\"bk5\",\"D5\",5,1,0,?)",[time()+5]);'; sleep 1
php "$A/cron.php" hostsync | grep -q '"ok":true' || { echo "::error::hostsync before adopt"; exit 1; }
php -r 'require "'"$A"'/bootstrap.php"; var_export(hosts_cfg_push());' | grep -q true || { echo "::error::cfg push"; exit 1; }
N0=$(cnt); mv "$A/storage/hosts.enc" /tmp/hosts.enc.bak; php -r 'require "'"$A"'/bootstrap.php"; App::q("DELETE FROM ws_docs WHERE ws_id=9");'
touch $HT/h1/public_html/abcdefgh12341/index.php
printf '\n%s|%s\n%s\n' "http://127.0.0.1:8095" "abcdefgh12341" "AAAA${KEY:4:40}" | TZ_HOSTS_TEST=1 php "$A/restore_bale.php" hostonly >/dev/null 2>&1 && { echo "::error::adopt with wrong key"; exit 1; }
printf '\n%s|%s\n%s\n' "http://127.0.0.1:8095" "abcdefgh12341" "$K12" | TZ_HOSTS_TEST=1 php "$A/restore_bale.php" hostonly >/tmp/ho.log 2>&1 || { cat /tmp/ho.log; echo "::error::hostonly restore"; exit 1; }
[ "$(cnt)" -ge "$N0" ] && [ "$(php -r 'require "'"$A"'/bootstrap.php"; echo App::one("SELECT COUNT(*) c FROM ws_docs WHERE ws_id=9 AND rid=\"bk5\"")["c"];')" = 1 ] || { cat /tmp/ho.log; echo "::error::hostonly incomplete $(cnt)/$N0"; exit 1; }
grep -rqs "'pk'" $HT/h1 || { echo "::error::receiver has no pk (challenge untested)"; exit 1; }
php "$A/cron.php" hostsync | grep -q '"ok":true' || { echo "::error::hostsync after adopt"; exit 1; }
kill $R1 2>/dev/null; echo "✓ restore from storage host without Bale (key proof)"
if grep -E "PHP (Fatal|Parse|Warning|Deprecated)" /tmp/php-api.log /tmp/php-adm.log | grep -v "JIT"; then echo "::error::PHP errors in log"; exit 1; fi
echo "server smoke OK"
