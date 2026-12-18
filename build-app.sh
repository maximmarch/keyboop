#!/bin/bash
# Собирает Keyboop.app напрямую через swiftc (SwiftPM в этой CLT сломан),
# кладёт Info.plist (LSUIElement) и ad-hoc подписывает.
set -e
cd "$(dirname "$0")"
PROJECT_ROOT="$(pwd -P)"

# Ежедневная резервная копия, привязанная к работе, а не к календарю. Сборка — самый честный
# признак того, что сегодня в проекте что-то менялось: в дни без сборок и терять нечего.
# Режим `daily` сам выходит за миллисекунды, если свежий снимок уже есть, поэтому цена этой
# строки — двадцать секунд раз в сутки. Сборку не роняем никогда: недоступное хранилище копий
# не повод не собрать приложение.
# ⚠️ Проверка на существование обязательна: этот скрипт публикуется на GitHub, а Tools/ — нет.
# Без неё у постороннего человека сборка начиналась бы с жалобы на отсутствующий файл.
# Именно `if`, а не `[ … ] && { … }`: при set -e неудачная проверка вернула бы 1 всем выражением
# и оборвала бы сборку ровно у того, у кого Tools/ нет — то есть у любого стороннего человека.
if [ -f Tools/backup.sh ]; then
  bash Tools/backup.sh daily || echo "  ⚠️ ежедневный бэкап не сделан"
fi

SWIFTDIR="/Library/Developer/CommandLineTools/usr/include/swift"
if [ -f "$SWIFTDIR/module.modulemap" ] && [ -f "$SWIFTDIR/bridging.modulemap" ]; then
  echo "⚠️  Сломанный toolchain: два modulemap определяют SwiftBridging."
  echo "    Почини один раз (нужен пароль):"
  echo "    sudo mv \"$SWIFTDIR/module.modulemap\" \"$SWIFTDIR/module.modulemap.bak-2023\""
  echo "    Затем запусти этот скрипт снова."
  echo
fi

# Куда собирать. По умолчанию в рабочую папку, но агент собирает в /tmp: пока автор работает в
# своей копии по обычному пути, пересборка туда же означала бы гасить приложение у него под руками,
# а перенос копии в другое место ломает выданные доступы (TCC привязан к пути и подписи).
APP="${KEYBOOP_BUILD_APP:-Keyboop.app}"
FRESH_BUILD="${KEYBOOP_BUILD_FRESH:-0}"
if [ "$FRESH_BUILD" = 1 ]; then
  if [ -n "${KEYBOOP_BUILD_APP:-}" ] || [ "${KEYBOOP_RELEASE:-}" = 1 ]; then
    echo "Fresh mode allocates its own path and supports development builds only." >&2
    exit 2
  fi
  FRESH_ROOT="$(mktemp -d /tmp/keyboop-build.XXXXXXXX)"
  APP="$FRESH_ROOT/Keyboop.app"
  echo "Fresh development bundle: $APP"
fi

# Local admin tools share the exact process classifier. Source releases may omit Tools/, so keep a
# minimal equivalent fallback here: v3 wins over the legacy flag it also carries.
if [ -f Tools/keyboop-process-safety.sh ]; then
  . Tools/keyboop-process-safety.sh
else
  keyboop_canonical_path() {
    python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"
  }
  keyboop_build_target_allowed() {
    local target project base
    target="$(keyboop_canonical_path "$1")" || return 1
    project="$(keyboop_canonical_path "$2")" || return 1
    base="$(basename "$target")"
    [ "$base" != ".app" ] || return 1
    case "$base" in *.app) ;; *) return 1 ;; esac
    case "$target" in
      "$project/"*.app|/private/tmp/*.app|/private/var/folders/*/T/*.app) return 0 ;;
      *) return 1 ;;
    esac
  }
  keyboop_process_executable() {
    python3 -c '
import ctypes, os, sys
lib = ctypes.CDLL("/usr/lib/libproc.dylib")
buf = ctypes.create_string_buffer(4096)
size = lib.proc_pidpath(ctypes.c_int(int(sys.argv[1])), buf, ctypes.c_uint32(len(buf)))
if size <= 0:
    raise SystemExit(1)
print(os.path.realpath(os.fsdecode(buf.value)))
' "$1" 2>/dev/null
  }
  keyboop_candidate_pids() {
    local candidates status
    if candidates="$(pgrep -x Keyboop 2>/dev/null)"; then
      printf '%s\n' "$candidates"
      return 0
    else
      status=$?
    fi
    [ "$status" -eq 1 ] || echo "?"
  }
  keyboop_process_pids() {
    local executable selector="${2:-any}" pid args kind physical
    executable="$(keyboop_canonical_path "$1")" || return 1
    while IFS= read -r pid; do
      [ -n "$pid" ] || continue
      physical="$(keyboop_process_executable "$pid" || true)"
      if [ -z "$physical" ]; then
        [ "$selector" = any ] || [ "$selector" = blocking ] || continue
        echo "$pid"
        continue
      fi
      [ "$physical" = "$executable" ] || continue
      args="$(ps -ww -o args= -p "$pid" 2>/dev/null || true)"
      if [ -z "$args" ]; then
        [ "$selector" = any ] || [ "$selector" = blocking ] || continue
        echo "$pid"
        continue
      fi
      case " $args " in
        *" --resource-guard-v3 "*) kind=persistent ;;
        *" --globe-guard "*) kind=legacy ;;
        *) kind=application ;;
      esac
      case "$selector:$kind" in
        application:application|persistent:persistent|blocking:application|blocking:persistent|any:*)
          echo "$pid" ;;
      esac
    done < <(keyboop_candidate_pids)
  }
fi
APP_ABSOLUTE="$(keyboop_canonical_path "$APP")"
if ! keyboop_build_target_allowed "$APP_ABSOLUTE" "$PROJECT_ROOT"; then
  echo "✗ небезопасный KEYBOOP_BUILD_APP: $APP_ABSOLUTE"
  echo "  Разрешён только *.app внутри проекта или системной временной папки."
  exit 2
fi
# From this point the checked path and the mutated path are identical. Never return to the raw
# alias supplied through KEYBOOP_BUILD_APP.
APP="$APP_ABSOLUTE"
EXECUTABLE="$APP_ABSOLUTE/Contents/MacOS/Keyboop"

# ⚠️ Пересборка бандла под РАБОТАЮЩИМ из него процессом запрещена: macOS перестаёт доверять
# клиенту, чей бандл изменился на диске, и coreaudiod МОЛЧА глушит ему микрофон — TCC отвечает
# authorized, буферы идут, но в них битовый ноль (инцидент 23.07.2026).
# Узкий legacy crash-scanner без `--resource-guard-v3` можно отличить по argv и не учитывать. Новый
# persistent helper принципиально другой: он может жить после GUI, удерживая global lock/receipt и
# повторяя OFF/restore. Перезаписывать его executable bundle до завершения cleanup нельзя.
if [ "$FRESH_BUILD" != 1 ]; then
  main_pids="$(keyboop_process_pids "$EXECUTABLE" application)"
  if [ -n "$main_pids" ]; then
    echo "✗ Keyboop сейчас запущен из $APP_ABSOLUTE — собирать под ним нельзя."
    # ⚠️ ГАСИМ ПО ПУТИ, А НЕ ПО ИМЕНИ. Здесь стояло `pkill -x Keyboop`, и эта подсказка обошлась
    # дорого: она гасит ЛЮБОЙ процесс с именем Keyboop, то есть заодно и боевую копию из
    # /Applications, которой человек в этот момент пользуется. У сборочной и у боевой копии общее
    # имя процесса и разные пути — значит и различать их надо путём.
    # И `-f`, а не `-9`: SIGKILL перехватить нельзя, а на выходе мы возвращаем системе роль клавиши
    # 🌐, иначе она остаётся сломанной до перезапуска (задача 96).
    echo "  Сначала:  pkill -f \"$EXECUTABLE\"        затем собери и:  open \"$APP\""
    exit 1
  fi
  persistent_pids="$(keyboop_process_pids "$EXECUTABLE" persistent)"
  if [ -n "$persistent_pids" ]; then
    echo "⏳ persistent resource helper завершает cleanup: $persistent_pids"
    for _ in $(seq 1 40); do
      persistent_pids="$(keyboop_process_pids "$EXECUTABLE" persistent)"
      [ -z "$persistent_pids" ] && break
      sleep 0.25
    done
    if [ -n "$persistent_pids" ]; then
      echo "✗ resource helper всё ещё держит незавершённую сессию: $persistent_pids"
      echo "  Bundle не перезаписываю; helper не посылаю сигналов. Проверь cleanup log/receipt."
      exit 1
    fi
  fi
fi

# ПРОВЕРКА ДУБЛЕЙ В L10n (25.07): Swift-словарь-литерал с повторяющимся ключом компилируется молча,
# но падает SIGTRAP при ПЕРВОМ обращении — то есть приложение не запускается вообще (Dictionary.init →
# one-time initialization function for strings). Ловим на сборке, а не по краш-репорту.
DUPES=$(python3 - <<'PYEOF'
import re, collections
src = open('Sources/Keyboop/L10n.swift', encoding='utf-8').read()
keys = re.findall(r'^\s*"([^"]+)":\s*\[', src, re.M)
print(",".join(k for k, c in collections.Counter(keys).items() if c > 1))
PYEOF
)
if [ -n "$DUPES" ]; then
  echo "✗ Дубликаты ключей в L10n.swift: $DUPES"
  echo "  Swift упадёт при запуске (SIGTRAP в Dictionary.init). Переименуй ключ и собери снова."
  exit 1
fi

echo "▸ swiftc compile…"
# Close the bounded-wait race: a GUI may have launched while the old helper was finishing. Perform
# one final exact-path check immediately before replacing any bundle contents.
if [ "$FRESH_BUILD" = 1 ]; then
  # No executable has ever existed at this private, newly allocated path.
  # mkdir must fail if anything has already appeared at the destination.
  mkdir "$APP"
else
  blocking_pids="$(keyboop_process_pids "$EXECUTABLE" blocking)"
  if [ -n "$blocking_pids" ]; then
    echo "✗ перед записью bundle снова появился GUI/persistent helper: $blocking_pids"
    echo "  Bundle оставляю без изменений."
    exit 1
  fi
fi
python3 script/configure-updates.py
bash script/prepare-build-deps.sh --check
if [ "$FRESH_BUILD" != 1 ]; then
  [ -z "$(keyboop_process_pids "$EXECUTABLE" blocking)" ] || { echo "Bundle became active" >&2; exit 1; }
  mkdir -p "$(dirname "$APP")"
  BUILD_STAGE="$(mktemp -d "$(dirname "$APP")/.keyboop-stage.XXXXXXXX")"
  trap 'rm -rf "$BUILD_STAGE"' EXIT
  APP="$BUILD_STAGE/$(basename "$APP_ABSOLUTE")"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# ⚠️ КРИТИЧНО: arm64-сборка transcribe.cpp ДОЛЖНА быть с CMAKE_OSX_DEPLOYMENT_TARGET=14.0.
# Без него cmake берёт таргет текущей системы → ggml-metal делает STRONG-ссылку на символы новых
# macOS → на Sonoma/14 dyld убивает процесс ДО main(). С таргетом 14.0 ggml отрабатывает корректно.
TRANSCRIBE="vendor/transcribe.cpp/install-macos14"
if [ ! -f "$TRANSCRIBE/lib/libtranscribe.a" ]; then
  echo "⚠️  transcribe.cpp не собран. Собери один раз:"
  echo "    cmake -S vendor/transcribe.cpp -B vendor/transcribe.cpp/build-macos14 \\"
  echo "      -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_ARCHITECTURES=arm64 \\"
  echo "      -DTRANSCRIBE_BUILD_SHARED=OFF -DTRANSCRIBE_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON && \\"
  echo "      cmake --build vendor/transcribe.cpp/build-macos14 --parallel && \\"
  echo "      cmake --install vendor/transcribe.cpp/build-macos14 --prefix $TRANSCRIBE"
  exit 1
fi

# Sparkle (автообновления): динамический фреймворк. Линкуем + rpath на Contents/Frameworks,
# куда сам фреймворк копируется ниже (с переподписью вложенных бинарей нашим Developer ID).
SPARKLE="vendor/sparkle"
swift_cache_args=()
if [ "$FRESH_BUILD" = 1 ]; then
  swift_cache_args=(-module-cache-path "${KEYBOOP_MODULE_CACHE:-$FRESH_ROOT/module-cache}")
fi
swiftc "${swift_cache_args[@]}" -O Sources/Keyboop/*.swift \
  -o "$APP/Contents/MacOS/Keyboop" \
  -swift-version 5 -target arm64-apple-macos14.0 \
  -import-objc-header Sources/Keyboop/transcribe-bridging.h \
  -I "$TRANSCRIBE/include" \
  -L "$TRANSCRIBE/lib" \
  -ltranscribe -lggml -lggml-cpu -lggml-metal -lggml-base -lc++ -lm \
  -framework AppKit -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework IOKit \
  -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework Metal -framework MetalKit -framework Accelerate -framework Foundation \
  -framework SwiftUI -Xlinker -weak_framework -Xlinker FoundationModels \
  -F "$SPARKLE" -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks

# ── Universal (Intel): второй проход под x86_64 + lipo. Включается KEYBOOP_UNIVERSAL=1
#    (release.sh включает всегда; dev-сборки по умолчанию arm64-only — вдвое быстрее).
#    x86-срез: transcribe.cpp из install-x86 (БЕЗ Metal — CPU/Accelerate).
if [ "${KEYBOOP_UNIVERSAL:-}" = "1" ]; then
  TX="vendor/transcribe.cpp/install-x86"
  if [ ! -f "$TX/lib/libtranscribe.a" ]; then
    echo "✗ Нет x86-сборки transcribe.cpp. Один раз собери:"
    echo "  cmake -S vendor/transcribe.cpp -B vendor/transcribe.cpp/build-x86 \\"
    echo "    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DCMAKE_OSX_ARCHITECTURES=x86_64 \\"
    echo "    -DTRANSCRIBE_BUILD_SHARED=OFF -DTRANSCRIBE_METAL=OFF -DTRANSCRIBE_X86_CONSERVATIVE=ON \\"
    echo "    -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON && \\"
    echo "    cmake --build vendor/transcribe.cpp/build-x86 --parallel && \\"
    echo "    cmake --install vendor/transcribe.cpp/build-x86 --prefix $TX"
    exit 1
  fi
  echo "▸ swiftc compile (x86_64 для universal)…"
  mv "$APP/Contents/MacOS/Keyboop" "$APP/Contents/MacOS/.Keyboop-arm64"
  swiftc "${swift_cache_args[@]}" -O Sources/Keyboop/*.swift \
    -o "$APP/Contents/MacOS/.Keyboop-x86" \
    -swift-version 5 -target x86_64-apple-macos13.0 \
    -import-objc-header Sources/Keyboop/transcribe-bridging.h \
    -I "$TX/include" \
    -L "$TX/lib" \
    -ltranscribe -lggml -lggml-cpu -lggml-base -lc++ -lm \
    -framework AppKit -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework IOKit \
    -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework Accelerate -framework Foundation \
    -framework SwiftUI -Xlinker -weak_framework -Xlinker FoundationModels \
    -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks
  lipo -create "$APP/Contents/MacOS/.Keyboop-arm64" "$APP/Contents/MacOS/.Keyboop-x86" \
       -output "$APP/Contents/MacOS/Keyboop"
  rm -f "$APP/Contents/MacOS/.Keyboop-arm64" "$APP/Contents/MacOS/.Keyboop-x86"
  echo "  universal: $(lipo -archs "$APP/Contents/MacOS/Keyboop")"
fi

# Native Messaging Host для браузерного расширения (KB-001).
if [ -f Sources/KeyboopNativeHost/main.swift ]; then
  mkdir -p "$APP/Contents/Helpers"
  swiftc "${swift_cache_args[@]}" -O Sources/KeyboopNativeHost/main.swift \
    -o "$APP/Contents/Helpers/KeyboopNativeHost" \
    -swift-version 5 -target arm64-apple-macos13.0 \
    -framework Foundation
  if [ "${KEYBOOP_UNIVERSAL:-}" = "1" ]; then
    mv "$APP/Contents/Helpers/KeyboopNativeHost" "$APP/Contents/Helpers/.KeyboopNativeHost-arm64"
    swiftc "${swift_cache_args[@]}" -O Sources/KeyboopNativeHost/main.swift \
      -o "$APP/Contents/Helpers/.KeyboopNativeHost-x86" \
      -swift-version 5 -target x86_64-apple-macos13.0 \
      -framework Foundation
    lipo -create "$APP/Contents/Helpers/.KeyboopNativeHost-arm64" "$APP/Contents/Helpers/.KeyboopNativeHost-x86" \
         -output "$APP/Contents/Helpers/KeyboopNativeHost"
    rm -f "$APP/Contents/Helpers/.KeyboopNativeHost-arm64" "$APP/Contents/Helpers/.KeyboopNativeHost-x86"
  fi
  chmod +x "$APP/Contents/Helpers/KeyboopNativeHost"
fi

# Chrome WebExtension в ресурсах бандла (для быстрого открытия/загрузки из Настроек → Сайты).
if [ -d Extensions/chrome ]; then
  mkdir -p "$APP/Contents/Resources/Extensions"
  ditto Extensions/chrome "$APP/Contents/Resources/Extensions/chrome"
  echo "  ресурс: Extensions/chrome (браузерный мост KB-001)"
fi

# Языковые данные (триграммы/словари) в bundle Resources
cp THIRD_PARTY.md "$APP/Contents/Resources/THIRD_PARTY.md"
stream_tools="$APP/Contents/Resources/gigaam-stream"
mkdir -p "$stream_tools"
cp tools/prepare-gigaam-stream.sh "$stream_tools/prepare.sh"
cp tools/{prepare_gigaam_stream.py,check_gigaam_stream.py,gigaam_stream_coreml.py,gigaam-stream-requirements.txt,gigaam-stream-coreml-requirements.txt} "$stream_tools/"
cp vendor/transcribe.cpp/samples/jfk.wav "$stream_tools/probe.wav"
bash tools/package-notices.sh "$APP"
cp Sources/Keyboop/Resources/*.json "$APP/Contents/Resources/" 2>/dev/null || echo "  (нет Resources/*.json — детектор будет без данных)"
# Знак Keyboop (template) для waveform в строке меню
cp Sources/Keyboop/Resources/menubar-mark.png "$APP/Contents/Resources/" 2>/dev/null || echo "  (нет menubar-mark.png — значок будет вектором-фолбэком)"

# Анимированный логотип (онбординг-герой). 59 КБ, без звука, h264.
cp Sources/Keyboop/Resources/keyboop-logo-anim.mp4 "$APP/Contents/Resources/" 2>/dev/null \
  && echo "  ресурс: keyboop-logo-anim.mp4 (онбординг)" \
  || echo "  (нет keyboop-logo-anim.mp4 — онбординг покажет статичную иконку)"

# Asset Catalog → coral как системный accent (чекбоксы/тумблеры/popup станут оранжевыми).
if [ -d Resources/Assets.xcassets ]; then
  actool Resources/Assets.xcassets --compile "$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 13.0 \
    --output-partial-info-plist /tmp/keyboop-assets-plist.plist >/dev/null 2>&1 \
    && echo "  ассеты: AccentColor (coral) скомпилирован" \
    || echo "  ассеты: actool не справился (accent останется системным)"
fi

# Иконка приложения (Finder/Dock/About/DMG).
cp Resources/AppIcon.icns "$APP/Contents/Resources/" 2>/dev/null \
  && echo "  иконка: AppIcon.icns" \
  || echo "  (нет Resources/AppIcon.icns — иконка дефолтная)"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Keyboop</string>
    <key>CFBundleDisplayName</key>     <string>Keyboop</string>
    <key>CFBundleIdentifier</key>      <string>ru.keyboop.app</string>
    <key>CFBundleVersion</key>         <string>0.6.11</string>
    <key>CFBundleShortVersionString</key> <string>0.6.11</string>
    <!-- Штамп сборки: подставляется ниже (sed по __BUILD_STAMP__). Логируется при запуске, чтобы по
         логу было ВИДНО, какую именно сборку гоняем. Прецедент 21.07: диагностировали баг по логу
         процесса, стартовавшего на 11 минут РАНЬШЕ пересборки, — то есть по коду без свежих правок. -->
    <key>KeyboopBuildStamp</key>       <string>__BUILD_STAMP__</string>
    <key>CFBundleExecutable</key>      <string>Keyboop</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <!-- Sparkle по-русски (баг-репорт: «You're up to date» в русском интерфейсе).
         У приложения НЕТ .lproj-папок (своя L10n) → macOS фиксирует язык процесса = en, и строки
         Sparkle.framework резолвятся в английский, хотя ru.lproj внутри фреймворка ЕСТЬ. Этот ключ —
         штатное решение Apple ровно для такого случая: каждый бандл (фреймворк) локализуется
         независимо от главного. Явный выбор языка в настройках синхронизируется через AppleLanguages
         (AppDelegate), так что диалоги Sparkle слушаются переключателя в приложении. -->
    <key>CFBundleAllowMixedLocalizations</key> <true/>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <!-- Пер-архитектурные минимумы: arm64 (transcribe.cpp с Metal GPU) требует macOS 14,
         x86_64 живёт с macOS 13 (CPU/Accelerate). -->
    <key>LSMinimumSystemVersionByArchitecture</key>
    <dict>
        <key>arm64</key>  <string>14.0</string>
        <key>x86_64</key> <string>13.0</string>
    </dict>
    <key>LSUIElement</key>             <true/>
    <key>NSAccentColorName</key>       <string>AccentColor</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSExceptionDomains</key>
        <dict>
            <key>127.0.0.1</key>
            <dict>
                <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
            </dict>
        </dict>
    </dict>
    <key>NSAudioCaptureUsageDescription</key> <string>Keyboop записывает системный звук и микрофон только по вашему ⌥-клику по значку, расшифровывает запись на этом Mac и никуда не отправляет.</string>
    <key>NSMicrophoneUsageDescription</key> <string>Keyboop распознаёт надиктованный текст локально, на вашем Mac. Аудио никуда не отправляется.</string>
    <!-- ⚠️ ЯВНЫЙ ОТКАЗ ОТ РЕЖИМА СОВМЕСТИМОСТИ С КОРПУСОМ КАМЕРЫ (13.08.2026).
         На маках с чёлкой система умеет менять активную область экрана так, чтобы она обходила
         корпус камеры: тогда вырез исчезает, сверху появляется ровная полоса, а safeAreaInsets
         обнуляется. Включается это НЕ настройкой человека, а автоматически, как только приложение,
         которому режим нужен, положит окно за корпусом камеры на текущем рабочем столе. Мы кладём
         туда остров НАМЕРЕННО и умеем это делать правильно, поэтому говорим системе false: тогда
         Finder не показывает у нас галочку «Подогнать под встроенную камеру» в «Свойствах», и
         включить её случайно нельзя. Ключ документирован:
         developer.apple.com/documentation/bundleresources/information-property-list/nsprefersdisplaysafeareacompatibilitymode -->
    <key>NSPrefersDisplaySafeAreaCompatibilityMode</key> <false/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>Keyboop — free &amp; open source</string>
    <!-- Sparkle (автообновления). В форке апстримный appcast keyboop.com отключён по умолчанию
         и для dev, и для release-сборок; при необходимости свой URL можно передать через KEYBOOP_FEED_URL. -->
    <key>SUEnableAutomaticChecks</key>         <true/>
    <key>SUAutomaticallyUpdate</key>           <false/>
    <key>SUEnableSystemProfiling</key>         <false/>
    <key>SUVerifyUpdateBeforeExtraction</key>  <true/>
    <key>SURequireSignedFeed</key>             <true/>
    <!-- Раз в 2 часа. Было раз в сутки, 29.07 стало 6 часов, 30.07 — 2 часа (решение автора).
         При суточном интервале момент проверки у каждого свой и сдвигается вслед за пробуждением
         Мака: релиз, выложенный днём, доезжал до части людей только на следующие сутки, и это
         выглядело как «автообновление не работает».
         Чем НЕ платим за учащение, по порядку:
         • Трафик — 12 запросов по 15 КБ в сутки на человека вместо одного. Это меньше, чем одна
           открытая вкладка делает за минуту.
         • Батарея — короткий GET, Мак от него не просыпается: Sparkle планирует проверку на время
           бодрствования, а не будильником.
         • Назойливость — и это главное, чего можно было бы бояться, но её нет. Найдя апдейт, Sparkle
           СКАЧИВАЕТ его и зовёт `willInstallUpdateOnQuit`; мы там возвращаем true и паркуем цикл
           (UpdaterController.swift:189), показав СВОЁ уведомление один раз. Пока человек не решил,
           дальнейшие проверки ничего не показывают, сколько бы их ни было. То есть интервал влияет
           только на скорость ПЕРВОГО обнаружения.
         Ниже часа опускать нельзя: Sparkle поднимет значение до своего минимума. 2 часа с запасом.
         Персонального значения в user defaults ни у кого нет (проверено: `defaults read ru.keyboop.app
         SUScheduledCheckInterval` → does not exist), поэтому новая цифра из Info.plist доедет до всех
         на ближайшем обновлении, а не только до новых установок. -->
    <key>SUScheduledCheckInterval</key>        <integer>7200</integer>
    <!-- Spotlight-алиасы: приложение находится по «лунищщз» (keyboop вслепую на RU-раскладке) и по
         функциональным синонимам. Видимое имя (CFBundleName/DisplayName) НЕ меняется — это отдельное
         метаполе индекса. macOS-ключ MDItemKeywords (без k-префикса; kMDItemKeywords — iOS). Внутри
         подписанного Info.plist → переживает codesign + нотаризацию + Sparkle-апдейт.
         Ref: developer.apple.com/forums/thread/761535 -->
    <key>MDItemKeywords</key>
    <string>лунищщз, keyboop, раскладка, punto, switcher</string>
</dict>
</plist>
PLIST

# Штамп сборки — реальные дата+время сборки в Info.plist (heredoc single-quoted, переменные там не
# раскрываются, поэтому подставляем sed'ом после). Логируется при запуске: по логу сразу видно,
# какую сборку гоняем (прецедент 21.07 — диагностика шла по процессу старше пересборки на 11 минут).
BUILD_STAMP="$(date '+%Y-%m-%d %H:%M')"
sed -i '' "s/__BUILD_STAMP__/$BUILD_STAMP/" "$APP/Contents/Info.plist"

python3 script/configure-updates.py "$APP/Contents/Info.plist"

# M4 (фикс инцидента 14.06): dev-сборкам — ОТДЕЛЬНЫЙ bundle id, чтобы они физически НЕ могли
# перехватить TCC/Accessibility у боевой ru.keyboop.app (две сборки с одним id, но разной подписью →
# конфликт designated requirement → TCC-запись инвалидируется, доступ слетает). Меняем PlistBuddy'ем
# ПОСЛЕ heredoc (он single-quoted, переменные не раскрывает) и ДО codesign (иначе порвём seal подписи).
# Заодно у dev снимаем SUFeedURL — пусть dev-сборка вообще не ходит за боевым appcast.
if [ "${KEYBOOP_RELEASE:-}" != "1" ]; then
  DEV_BUNDLE_ID="${KEYBOOP_DEV_BUNDLE_ID:-ru.keyboop.app.dev}"
  if [ "$DEV_BUNDLE_ID" = "ru.keyboop.app" ]; then
    echo "✗ dev/experimental build must not reuse production bundle id ru.keyboop.app" >&2
    exit 2
  fi
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DEV_BUNDLE_ID" "$APP/Contents/Info.plist"
  if [ "$DEV_BUNDLE_ID" = "ru.keyboop.app.dev" ] && [ "${KEYBOOP_HYBRID_QWEN:-0}" = "1" ]; then
    /usr/libexec/PlistBuddy -c "Add :KeyboopHybridQwen bool true" "$APP/Contents/Info.plist"
  fi
  if [ "$DEV_BUNDLE_ID" = "ru.keyboop.app.stage46" ]; then
    PILOT_VERSION=0.6.4
    for key in CFBundleShortVersionString CFBundleVersion; do
      /usr/libexec/PlistBuddy -c "Set :$key $PILOT_VERSION" "$APP/Contents/Info.plist"
    done
    for key in CFBundleDisplayName CFBundleName; do
      /usr/libexec/PlistBuddy -c "Set :$key Keyboop Pilot" "$APP/Contents/Info.plist"
    done
  fi
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Delete :MDItemKeywords" "$APP/Contents/Info.plist" 2>/dev/null || true
  echo "  dev: bundle id → $DEV_BUNDLE_ID (TCC, UserDefaults и Application Support изолированы от боевой), SUFeedURL + Spotlight-ключи сняты"
fi

# Подпись. Два режима:
#   • DEV (по умолчанию) — self-signed "Keyboop Dev", без timestamp/hardened runtime; entitlements
#     с disable-library-validation, чтобы загрузить встроенный Sparkle.framework. Для локалки.
#   • RELEASE (KEYBOOP_RELEASE=1) — Developer ID + hardened runtime + timestamp (нотаризация). Один
#     Developer ID на всё → Library Validation проходит сама, ослаблять её НЕ нужно.
SIGN_ID="${KEYBOOP_SIGN_ID:-Keyboop Dev}"
if [ "${KEYBOOP_RELEASE:-}" = "1" ]; then
  ENT="Keyboop.entitlements"
  CS_OPTS="--options runtime --timestamp"
else
  ENT="Keyboop-dev.entitlements"
  CS_OPTS="--timestamp=none"
fi

bash tools/package-llama.sh "$APP" "$SIGN_ID" $CS_OPTS
bash tools/package-sage.sh "$APP" "$SIGN_ID" $CS_OPTS

# Встраиваем Sparkle.framework в бандл (ditto сохраняет симлинки версий и права).
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# Переподписываем вложенные бинари Sparkle нашим SIGN_ID ИЗНУТРИ НАРУЖУ, без --deep (Xcode делает это
# сам, swiftc — нет; --deep — частый источник ошибок нотаризации). XPC сохраняют свои entitlements.
FW="$APP/Contents/Frameworks/Sparkle.framework"; FV="$FW/Versions/B"
codesign -f -s "$SIGN_ID" $CS_OPTS --preserve-metadata=entitlements "$FV/XPCServices/Downloader.xpc"
codesign -f -s "$SIGN_ID" $CS_OPTS --preserve-metadata=entitlements "$FV/XPCServices/Installer.xpc"
codesign -f -s "$SIGN_ID" $CS_OPTS "$FV/Updater.app"
codesign -f -s "$SIGN_ID" $CS_OPTS "$FV/Autoupdate"
codesign -f -s "$SIGN_ID" $CS_OPTS "$FW" \
  && echo "  Sparkle.framework встроен и переподписан ($SIGN_ID)" \
  || { echo "  ⚠️  ОШИБКА переподписи Sparkle"; [ "${KEYBOOP_RELEASE:-}" = "1" ] && exit 1; }

if [ -f "$APP/Contents/Helpers/KeyboopNativeHost" ]; then
  if ! codesign -f -s "$SIGN_ID" $CS_OPTS "$APP/Contents/Helpers/KeyboopNativeHost" 2>/dev/null; then
    [ "${KEYBOOP_RELEASE:-}" = "1" ] && { echo "  ⚠️  ОШИБКА подписи KeyboopNativeHost"; exit 1; }
    codesign -f -s - "$APP/Contents/Helpers/KeyboopNativeHost" >/dev/null 2>&1 || true
  fi
fi

# Подписываем само приложение (после вложенных — печатает бандл целиком).
if codesign --force --sign "$SIGN_ID" --entitlements "$ENT" $CS_OPTS "$APP" 2>/dev/null; then
  echo "  подпись: «$SIGN_ID» + entitlements + Sparkle"
elif [ "${KEYBOOP_RELEASE:-}" = "1" ]; then
  echo "  ⚠️  ОШИБКА: не удалось подписать релиз «$SIGN_ID» (есть ли Developer ID в связке?)"; exit 1
else
  codesign --force --sign - --entitlements "$ENT" "$APP" >/dev/null 2>&1 || true
  echo "  подпись: ⚠️  ad-hoc (нет '$SIGN_ID')"
fi

# Пост-проверка целостности подписи. Строгая верификация ловит «unsealed contents»
# (напр. случайно вложенный бандл от 'cp -R app существующая_папка') и битую подпись ДО установки.
# Битый бандл → trustd видит сломанную подпись → TCC переспрашивает Accessibility каждый раз.
# Прецедент (2026-06-09): ручной 'cp -R Keyboop.app /Applications/Keyboop.app' при существующем
# приёмнике вложил бандл внутрь (Keyboop.app/Keyboop.app) → unsealed contents → слетал TCC, и
# запускалась СТАРАЯ версия. DEV устанавливается через install-local.sh с проверкой staging на целевом томе и атомарной заменой.
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
  echo "  проверка: codesign --deep --strict OK (бандл запечатан, TCC стабилен)"
else
  echo "  ⚠️  ОШИБКА: codesign --deep --strict НЕ прошёл — бандл битый, TCC будет слетать:"
  codesign --verify --deep --strict "$APP" 2>&1 | sed 's/^/      /'
  exit 1
fi

if [ "${KEYBOOP_RELEASE:-}" = "1" ]; then
  # A release is distributable only if the app was signed with a Developer ID Application certificate.
  codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP"
fi

if [ "$FRESH_BUILD" != 1 ]; then
  [ -z "$(keyboop_process_pids "$EXECUTABLE" blocking)" ] || { echo "Bundle became active" >&2; exit 1; }
  python3 script/install-dev-bundle.py --publish-build "$APP" "$APP_ABSOLUTE"
  APP="$APP_ABSOLUTE"
fi

echo "✓ Готово: $APP"
echo "  Запуск:  open \"$APP\"  (или bash install-local.sh — проверенная установка в /Applications/Keyboop Dev.app)"
