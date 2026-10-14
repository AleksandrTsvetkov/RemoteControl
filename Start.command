#!/bin/zsh
set -euo pipefail
task_root=${0:A:h}
if [[ ! -x "$task_root/build/RemoteControl.app/Contents/MacOS/RemoteControl" ]]; then
  /bin/zsh "$task_root/build.sh"
fi
/usr/bin/open "$task_root/build/RemoteControl.app"

