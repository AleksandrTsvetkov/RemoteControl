#!/bin/zsh
set -euo pipefail
task_root=${0:A:h}
cd "$task_root"
mkdir -p build/module-cache
/usr/bin/swiftc -swift-version 5 -module-cache-path build/module-cache \
  Sources/HTTP.swift Sources/Chrome.swift Sources/Player.swift Sources/API.swift Tests/main.swift -o build/remote-tests
build/remote-tests "$@"
node Tests/youtube.test.cjs
node --check Web/app.js
print "Проверки пройдены."

