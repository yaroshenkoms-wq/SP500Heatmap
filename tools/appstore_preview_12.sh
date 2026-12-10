#!/bin/zsh
# Видео App Preview 1.2: одна непрерывная запись экрана общего симулятора (очередь sim-queue), сцены режутся по времени.
#   APP=<SP500Heatmap.app Debug, BASE_URL боевой> tools/appstore_preview_12.sh <iphone|ipad> <en|es|…> <папка>
# Результат: <папка>/<сцена>.mp4 (30 к/с, без звука). KEEP=1 — не отдавать симулятор после работы.
set -e
[ -n "$TRACE" ] && set -x
dev=${1:-iphone}; lang=${2:-en}; OUT=${3:?папка}
BUNDLE=com.maximyaroshenko.SP500Heatmap2
APP=${APP:?путь к SP500Heatmap.app}
TOOLS=${0:A:h}
mkdir -p $OUT; rm -f $OUT/*.mp4(N) $OUT/stop $OUT/t0 $OUT/marks
for _t in $(seq 1 40); do id=$(~/.claude/bin/sim-queue take $dev | tail -1); [ ${#id} -eq 36 ] && break; done
[ ${#id} -eq 36 ] || { echo "симулятор не получен"; exit 1; }
# перезагрузка: снимает зависшую прошлую запись («Host recording is already in progress»)
xcrun simctl shutdown $id 2>/dev/null || true
xcrun simctl boot $id
xcrun simctl bootstatus $id -b > /dev/null
xcrun simctl status_bar $id override --time 9:41 --batteryState charged --batteryLevel 100 --cellularMode active --cellularBars 4 --wifiBars 3
xcrun simctl uninstall $id $BUNDLE 2>/dev/null || true
xcrun simctl install $id $APP
xcrun simctl spawn $id defaults write $BUNDLE appLanguage $lang
# прогрев: первый запуск качает данные и кэширует их
xcrun simctl launch $id $BUNDLE > /dev/null; sleep 15
xcrun simctl launch $id $BUNDLE -openIndex crypto50 --terminate-running-process > /dev/null; sleep 10
xcrun simctl terminate $id $BUNDLE 2>/dev/null || true; sleep 3
python3 $TOOLS/simrec.py $id $OUT/full.mp4 $OUT/stop $OUT/t0 &
rp=$!
sleep 3
# сцена | ключи запуска | ожидание после запуска (загрузка) | длина
scenes=(
  "world||9|5"
  "crypto|-openIndex crypto50|9|5"
  "replay|-openIndex sp500 -openScreen replay|6|15"
  "smart|-openScreen smartsection|8|4"
  "tax|-demoPortfolio YES -demoMulti YES -openScreen tax|8|4"
  "portfolio|-openTab portfolio -demoPortfolio YES|8|4"
)
for s in $scenes; do
  name=${s%%|*}; rest=${s#*|}; args=${rest%%|*}; rest=${rest#*|}; wait=${rest%%|*}; rec=${rest#*|}
  xcrun simctl terminate $id $BUNDLE 2>/dev/null || true
  sleep 2   # главный экран, чтобы у приложения не было «◀ Назад в …»
  t=$(python3 -c 'import time;print(f"{time.time():.3f}")')
  xcrun simctl launch $id $BUNDLE ${=args} > /dev/null
  echo "$name $t $wait $rec" >> $OUT/marks
  sleep $((wait + rec + 1))
  ~/.claude/bin/sim-queue touch >/dev/null 2>&1 || true
done
touch $OUT/stop; wait $rp
xcrun simctl terminate $id $BUNDLE 2>/dev/null || true
xcrun simctl status_bar $id clear 2>/dev/null || true
[ -n "$KEEP" ] || ~/.claude/bin/sim-queue free --app $BUNDLE
t0=$(cat $OUT/t0)
while read name t wait rec; do
  ss=$(python3 -c "print(round($t - $t0 + $wait, 2))")
  ffmpeg -nostdin -loglevel error -y -i $OUT/full.mp4 -vf "tpad=stop_mode=clone:stop_duration=30,fps=30,trim=start=$ss:duration=$rec,setpts=PTS-STARTPTS" -an -c:v libx264 -pix_fmt yuv420p -crf 16 $OUT/$name.mp4
done < $OUT/marks
