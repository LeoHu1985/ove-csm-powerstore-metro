#!/bin/bash
# 用 root crontab 创建一个一次性的 cron 任务，在 START_TIME 指定的时间于 VM 内运行 fio（持续 12 小时）。
# 任务跑完后会把自己从 crontab 删除。
# fio 的日志（*_bw/_iops/_lat/_clat/_slat.*.log）和标准输出都放在 LOG_DIR。
#
# 用法（在 VM 内执行）：sudo bash fio_cron.sh
# 注意：fio 对 /dev/vdd 做随机读写，会破坏该盘上的数据。

set -euo pipefail

LOG_DIR=/home/centos/local
DEVICE=/dev/vdd
RUNNER=/usr/local/bin/fio_jitter_test.sh
TAG="# fio_jitter_test"   # 用来在 crontab 里识别这条任务
START_TIME="2026-12-08 12:00"   # 开始时间（VM 本地时区），按需修改
RUNTIME=43200                    # fio 运行时长，单位秒（12 小时）

# ---------- 前置检查 ----------
[[ $EUID -eq 0 ]] || { echo "请用 root 执行：sudo bash $0"; exit 1; }
command -v fio >/dev/null   || { echo "未安装 fio，先执行：dnf install -y fio"; exit 1; }
command -v crontab >/dev/null || { echo "未安装 cron，先执行：dnf install -y cronie && systemctl enable --now crond"; exit 1; }
[[ -b $DEVICE ]] || { echo "$DEVICE 不是块设备，请检查 lsblk"; exit 1; }
systemctl is-active --quiet crond || systemctl enable --now crond
mkdir -p "$LOG_DIR"
START_TS=$(date -d "$START_TIME" +%s) || { echo "START_TIME 格式不对：$START_TIME"; exit 1; }
(( START_TS > $(date +%s) + 60 )) || { echo "START_TIME 必须晚于当前时间至少 1 分钟（当前 $(date '+%F %T')）"; exit 1; }

# ---------- 生成 fio 运行脚本 ----------
cat > "$RUNNER" <<EOF
#!/bin/bash
# 先从 crontab 删除自己，保证只运行一次
crontab -l 2>/dev/null | grep -v '$TAG' | crontab -

cd $LOG_DIR || exit 1
# 删除上一次 fio 运行留下的日志（只删本测试产生的文件）
rm -f $LOG_DIR/storage_perf_*.log $LOG_DIR/fio_jitter_test.out
echo "start: \$(date '+%F %T')" > $LOG_DIR/fio_jitter_test.out
fio --name=jitter_test --filename=$DEVICE --size=10G \\
    --ioengine=libaio --direct=1 --rw=randrw --rwmixread=80 --bs=4k \\
    --iodepth=32 --numjobs=4 --runtime=$RUNTIME --time_based --group_reporting \\
    --log_avg_msec=20000 \\
    --write_bw_log=storage_perf \\
    --write_iops_log=storage_perf \\
    --write_lat_log=storage_perf \\
    --status-interval=60 >> $LOG_DIR/fio_jitter_test.out 2>&1
RC=\$?
echo "end: \$(date '+%F %T')  rc=\$RC" >> $LOG_DIR/fio_jitter_test.out
EOF
chmod +x "$RUNNER"

# ---------- 写入 crontab：在 START_TIME 运行 ----------
read -r MIN HOUR DOM MON <<< "$(date -d "@$START_TS" '+%-M %-H %-d %-m')"
CRON_LINE="$MIN $HOUR $DOM $MON * $RUNNER $TAG"

# 先删掉旧的同名任务，再加入新的
( crontab -l 2>/dev/null | grep -v "$TAG" || true; echo "$CRON_LINE" ) | crontab -

echo "当前时间：$(date '+%F %T')"
echo "计划运行：$(date -d "@$START_TS" '+%F %H:%M')"
echo "预计结束：$(date -d "@$((START_TS + RUNTIME))" '+%F %H:%M')"
echo "已写入 crontab："
crontab -l | grep "$TAG"
echo
echo "查看进度：tail -f $LOG_DIR/fio_jitter_test.out"
echo "查看日志：ls -l $LOG_DIR/storage_perf_*.log"
