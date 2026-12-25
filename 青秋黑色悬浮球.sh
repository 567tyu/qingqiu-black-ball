#!/system/bin/sh
# ============================================================================
#  青秋 · 黑色悬浮球（单文件 sh 源码 + 内嵌 dex）      作者：青秋
# ============================================================================
#  【一句话】不用装 APK，一个 sh 就能在安卓上挂一个能拖动、能点击的黑色悬浮球。
#  运行条件：root(uid 0) 或 adb/Shizuku 的 shell(uid 2000)。普通 App 身份跑不了
#            （写不了 /data/local/tmp，也拿不到悬浮窗）。
#  用法：
#      sh 青秋黑色悬浮球.sh          启动（后台运行，日志在 $DIR/ball.log）
#      sh 青秋黑色悬浮球.sh stop     停止（写 stop.flag，球自己撤窗退出）
#
# ----------------------------------------------------------------------------
#  【一、渲染是怎么做的（以及为什么换过好几次）】
#  1) 最早的方案：SurfaceFlinger 层（SurfaceComposerClient.CreateSurface +
#     ANativeWindow + EGL/OpenGL + Dear ImGui 自绘）。
#     - 优点：不依赖 WindowManager，可以设 eSecure/eSkipScreenshot 防录屏。
#     - 缺点：这层不在 WindowManager 里，InputFlinger 不会给它分发触摸，
#       所以必须另找触摸来源（evdev /dev/input 或别的窗口转发坐标）。
#  2) 触摸转发方案（APK 透明 View → TCP/本地 socket → 面板进程）：
#     - 把透明悬浮窗收到的触摸（rawX/rawY 或归一化 0~1）发给渲染进程去命中测试。
#     - 大坑：手机开了「分辨率/显示大小缩放」后，App 窗口的逻辑像素和
#       SurfaceFlinger 层的物理像素不是 1:1，得到的现象就是「点哪偏哪」。
#       修法：窗口里用 ev.getX()/getWidth() 做 0~1 归一化，渲染端再乘自己的屏幕。
#  3) 现在推荐的方案（本文件就是）：直接用普通 WindowManager 悬浮窗 + 自定义
#     View，在 onDraw(Canvas) 里画。触摸和画面在同一个 View：
#       - ev.getX()/getY() 是本地坐标（相对本 View 左上角）
#       - ev.getRawX()/getRawY() 是整屏坐标（拖窗口时用这个算位移）
#     同一个 View 自己画、自己收 onTouchEvent → 永远点哪准哪，不存在偏移。
#
#  【二、app_process 里怎么拿到 Context 和 WindowManager】
#      Class<?> at = Class.forName("android.app.ActivityThread");
#      Object th = at.getMethod("systemMain").invoke(null);
#      Context ctx = (Context) at.getMethod("getSystemContext").invoke(th);
#      WindowManager wm = (WindowManager) ctx.getSystemService(Context.WINDOW_SERVICE);
#    窗口类型：优先 TYPE_APPLICATION_OVERLAY(2038)；抛异常就降级试 2005(TYPE_PHONE)、
#    2010(TYPE_SYSTEM_ERROR)。flags 常用：
#      FLAG_NOT_FOCUSABLE（不抢焦点/不弹输入法）
#      FLAG_NOT_TOUCH_MODAL（窗外触摸不被拦截，只有球所在区域响应）
#      FLAG_LAYOUT_IN_SCREEN / FLAG_LAYOUT_NO_LIMITS（可以盖到状态栏区域）
#    注意：别加 FLAG_NOT_TOUCHABLE，否则收不到触摸。
#
#  【三、悬浮球怎么画】
#      View.onDraw(Canvas)：黑色圆 0xF0000000 + 外圈柔光 0x33000000 +
#      灰白描边 0xFFB0B0B0 + 左上角一点高光 0x44FFFFFF。
#      尺寸用密度：radius = density * 28（28dp），窗口宽高 WRAP_CONTENT。
#      要防录屏就换回 SurfaceFlinger 方案（代价：触摸要另找来源，见上面）。
#
#  【四、触摸 / 拖拽 / 点击 / 长按 怎么写（按钮回调在哪）】
#      onTouchEvent：
#        ACTION_DOWN  记录 raw 起点、窗口起点 lp.x/lp.y，postDelayed(长按, 600ms)
#        ACTION_MOVE  位移超过 16px 判定为拖动 → lp.x = startX + (rawX - downX)
#                     wm.updateViewLayout(view, lp)；拖动时取消长按
#        ACTION_UP    没在拖、按下时间 < 600ms → 判定点击 → click()
#      所以「按钮」= click() 这个函数，点击后要干的事都写在里面。
#
#  【五、声音 / 震动 怎么调】
#      提示音：ToneGenerator tg = new ToneGenerator(AudioManager.STREAM_MUSIC, 90);
#              tg.startTone(ToneGenerator.TONE_PROP_BEEP, 90); tg.release();
#      震动：  Vibrator v = (Vibrator) ctx.getSystemService(Context.VIBRATOR_SERVICE);
#              API>=26: v.vibrate(VibrationEffect.createOneShot(40, DEFAULT_AMPLITUDE));
#              低版本:  v.vibrate(40);
#      注意：app_process 以 shell/root 身份跑时通常没有 VIBRATE 权限，vibrate()
#      会抛 SecurityException → 必须 try/catch，失败就当没震动。
#      ToneGenerator 一般可用。
#
#  【六、为什么以前会「触控失效 / 点不动 / 点哪偏哪」——经验汇总】
#      · 触控失效-1：进程 uid 不对。普通 App uid(如 12216) 在 /data/local/tmp 下
#        没写权限，脚本会刷 Permission denied 且拿不到悬浮窗。
#        只认 uid 0(root) 或 uid 2000(adb shell / Shizuku)。
#      · 触控失效-2：SurfaceFlinger 层不在 WindowManager 里，系统不给它发触摸；
#        必须靠 evdev 直接读 /dev/input（设备名可能是 input_mt_wrapper），
#        或者让一个真正的悬浮窗 View 转坐标。evdev 要自己按 max/min 和旋转方向换算。
#      · 触控失效-3：应用没「显示在其他应用上层」权限；或窗口加了 NOT_TOUCHABLE；
#        或触摸层 alpha=0 被系统优化掉；或透明度 0.01 的 1x1 小窗在部分机型不派发。
#      · 触控失效-4：两层叠加（旧的透明层没删干净），触摸被上层吃掉。
#        启动前先 pkill 旧实例、清旧标记文件。
#      · 点哪偏哪：窗口坐标和渲染坐标两套像素（缩放/状态栏/挖孔/旋转）→ 归一化，
#        或者干脆像本文件一样：同一个 View 画、同一个 View 收触摸。
#      · 旋转：如果自己做屏幕适配，锁竖屏或按 Configuration.orientation 重算。
#      · 跨 uid 残留：root 跑过一次会在目录留下 root 属主文件，之后 uid 2000
#        删不掉（rm: Permission denied）→ 先 su chown，或换一个自己的目录。
#
#  【七、ADB 端口（不用 su 也能执行脚本的思路）】
#      手机 adbd 开 TCP： su -c "setprop service.adb.root 1;
#                              setprop service.adb.tcp.port 5555; stop adbd; start adbd"
#      （service.adb.root 1 会让 adbd 以 root 跑，adb 协议连上就是 root shell）
#      PC/App 端纯 Java ADB 协议（不走 adb 命令行，绕过「拦截 adb 执行 sh」）：
#        TCP 连 127.0.0.1:5555 → 发 CNXN(版本 0x01000000, "host::\0")
#        → 收到 AUTH(TOKEN)：用 RSA 私钥做 SHA1withRSA 签名回 AUTH(SIGNATURE)；
#          第二次再要就发 AUTH(RSAPUBLICKEY)（公钥编码：modulus_words、n0inv、
#          小端 modulus、rr、exponent），手机上点「允许 USB 调试」
#        → 收到 CNXN 成功 → OPEN "shell:<命令>" 执行；推文件用 "sync:" 服务 SEND/DATA/DONE
#      无线调试/配对给的端口是随机的，要在 App 里让用户填端口号再连。
#
#  【八、Shizuku / 云端更新 / 关闭方式（之前项目里的做法）】
#      · Shizuku：应用内申请权限后 newProcess 跑，身份是 shell(2000)。
#      · 云更新：坚果云 WebDAV，version.txt 放最新脚本 md5，启动时比对 md5，
#        不一致就整包下载覆盖；账号密码不要写进公开仓库，自己填。
#      · 划掉终端(后台)自动关闭：启动器把终端 App 的 pid 写进 anchor.pid，
#        后台每 0.5s `kill -0 $ANCHOR`，进程没了就写 stop.flag。
#      · 手动退出：写 stop.flag（本文件每 300ms 检查一次）或长按球 600ms。
#
#  【九、怎么重新编译内嵌的 dex（自己改完 Java 后）】
#      javac -cp $ANDROID_SDK/platforms/android-35/android.jar -d . camp/Ball.java
#      $ANDROID_SDK/build-tools/35.0.0/d8 --min-api 24 --output out camp/*.class
#      base64 out/classes.dex | gzip -9   → 替换本文件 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 段
#      运行：CLASSPATH=$DIR/ball.dex app_process /system/bin camp.Ball $DIR
# ============================================================================

DIR="/data/local/tmp/qingqiu_ball"
MODE="$1"

# ---------- 身份检查：只认 root(0) 或 adb/Shizuku 的 shell(2000) ----------
UIDNOW=$(id -u)
if [ "$UIDNOW" != "0" ] && [ "$UIDNOW" != "2000" ]; then
  if command -v su > /dev/null 2>&1 && su -c 'id -u' 2>/dev/null | grep -q '^0'; then
    exec su -c "sh $0 $*"
  fi
  echo "[-] 当前 uid=$UIDNOW（普通 App），写不了 /data/local/tmp。请用 root 或 adb shell 运行。"
  exit 3
fi
[ "$UIDNOW" = "2000" ] && DIR="/data/local/tmp/qingqiu_ball_s"

# ---------- 内嵌 dex ----------
DEX_B64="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"

case "$MODE" in
  stop)
    touch "$DIR/stop.flag" 2>/dev/null
    echo "[*] 已发送停止信号"
    exit 0
    ;;
esac

mkdir -p "$DIR" 2>/dev/null || { echo "[-] 无法创建 $DIR"; exit 2; }
# 目录里有别人 uid 的文件就换目录
touch "$DIR/.t" 2>/dev/null || { DIR="${DIR}_$UIDNOW"; mkdir -p "$DIR" 2>/dev/null; }
rm -f "$DIR/.t" 2>/dev/null

printf '%s' "$DEX_B64" | base64 -d | gzip -dc > "$DIR/ball.dex" || { echo "[-] 解 dex 失败"; exit 3; }
rm -f "$DIR/stop.flag"

# 清掉旧实例
pkill -f "camp.Ball" 2>/dev/null

setsid sh -c "CLASSPATH='$DIR/ball.dex' app_process /system/bin camp.Ball '$DIR' >> '$DIR/ball.log' 2>&1 < /dev/null &" 
echo $! > "$DIR/ball.pid"
sleep 1
if pidof app_process > /dev/null 2>&1 || cat "$DIR/ball.log" 2>/dev/null | grep -q "Ball 就绪"; then
  echo "[*] 黑色悬浮球已启动（日志：$DIR/ball.log）"
  echo "    拖动=按住移动  单击=按钮(提示音+震动)  长按600ms=退出"
  echo "    停止： sh $0 stop"
else
  echo "[!] 没起来，看日志 $DIR/ball.log"
  tail -n 10 "$DIR/ball.log" 2>/dev/null
fi
