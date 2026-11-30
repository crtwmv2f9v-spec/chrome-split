#!/usr/bin/env python3
"""Install/update the Alfred 5 'ChromeSplit' workflow (keyword: split)."""
import os
import plistlib
import shutil
import sys

WORKFLOW_DIR = os.path.expanduser(
    "~/Library/Application Support/Alfred/Alfred.alfredpreferences/workflows/user.workflow.CHROMESPLIT-4060-LAYOUT"
)

SCRIPT_FILTER_UID = "A1B2C3D4-1111-4000-8000-000000000001"
ACTION_SCRIPT_UID = "A1B2C3D4-2222-4000-8000-000000000002"

FILTER_SCRIPT = r'''#!/bin/bash
STATE="未开启"
PCT_LEFT=40
TRUST_HINT=""
if [ -f /tmp/chromesplit.status.json ]; then
  if grep -q '"active":true' /tmp/chromesplit.status.json 2>/dev/null; then
    STATE="已开启"
  fi
  if grep -q '"trusted":false' /tmp/chromesplit.status.json 2>/dev/null; then
    TRUST_HINT=" · 首次使用需在辅助功能勾选 ChromeSplit"
  fi
  RAW_RATIO=$(sed -n 's/.*"ratio":\([0-9.]*\).*/\1/p' /tmp/chromesplit.status.json 2>/dev/null)
  if [ -n "$RAW_RATIO" ]; then
    PCT_LEFT=$(awk -v r="$RAW_RATIO" 'BEGIN { printf "%d", (r * 100 + 0.5) }')
  fi
fi
PCT_RIGHT=$((100 - PCT_LEFT))

cat <<EOF
{
  "items": [
    {
      "uid": "toggle",
      "title": "一键分屏 / 开关自动贴靠（当前：${STATE}）",
      "subtitle": "左 Chrome ${PCT_LEFT}% ｜ 右侧工作 App 自动贴靠 ${PCT_RIGHT}%（快捷键 ⌃⌥L）${TRUST_HINT}",
      "arg": "toggle",
      "match": "toggle split layout fenping on off 分屏"
    },
    {
      "uid": "snap",
      "title": "立即重新贴齐全部窗口",
      "subtitle": "Chrome 归位左端，Antigravity 等全部窗口贴紧右侧",
      "arg": "snap",
      "match": "snap resnap on align 归位 对齐"
    },
    {
      "uid": "restore",
      "title": "还原分屏前窗口",
      "subtitle": "关闭自动贴靠并恢复原位置与尺寸（快捷键 ⌃⌥R）",
      "arg": "restore",
      "match": "restore undo reset 还原 恢复"
    },
    {
      "uid": "off",
      "title": "暂停自动贴靠（保持当前窗口不动）",
      "subtitle": "暂时关闭新 App 自动贴靠，方便自由拖窗/全屏",
      "arg": "off",
      "match": "off pause disable 暂停 关闭"
    },
    {
      "uid": "ratio40",
      "title": "比例 40% / 60%（默认）",
      "subtitle": "Chrome 占左 40%（1024px），右侧工作区 60%（1536px）",
      "arg": "ratio:0.40",
      "match": "40 40/60 default 默认"
    },
    {
      "uid": "ratio45",
      "title": "比例 45% / 55%",
      "subtitle": "Chrome 占左 45%（1152px），右侧工作区 55%（1408px）",
      "arg": "ratio:0.45",
      "match": "45 45/55"
    },
    {
      "uid": "ratio50",
      "title": "比例 50% / 50%",
      "subtitle": "左右对半（各 1280px）",
      "arg": "ratio:0.50",
      "match": "50 50/50 half 对半"
    },
    {
      "uid": "ratio60",
      "title": "比例 60% / 40%",
      "subtitle": "左宽右窄（Chrome 1536px / 右侧 1024px）",
      "arg": "ratio:0.60",
      "match": "60 60/40"
    }
  ]
}
EOF
'''

ACTION_SCRIPT = r'''#!/bin/bash
CMD="${1:-toggle}"
"$HOME/.local/bin/chrome-split" "$CMD"
'''

plist_data = {
    "bundleid": "com.local.chromesplit.alfred",
    "category": "Productivity",
    "connections": {
        SCRIPT_FILTER_UID: [
            {
                "destinationuid": ACTION_SCRIPT_UID,
                "modifiers": 0,
                "modifiersubtext": "",
                "vitoclose": False,
            }
        ]
    },
    "createdby": "ChromeSplit",
    "description": "一键左 Chrome (40%) + 右侧工作 App 自动贴靠 (60%)",
    "disabled": False,
    "name": "ChromeSplit",
    "objects": [
        {
            "config": {
                "alfredfiltersresults": True,
                "alfredfiltersresultsmatchmode": 0,
                "argumenttreatemptyqueryasnil": True,
                "argumenttrimmode": 0,
                "argumenttype": 1,
                "escaping": 102,
                "keyword": "split",
                "queuedelaycustom": 1,
                "queuedelayimmediatelyinitially": True,
                "queuedelaymode": 0,
                "queuemode": 1,
                "runningsubtext": "加载分屏布局选项...",
                "script": FILTER_SCRIPT,
                "scriptargtype": 1,
                "scriptfile": "",
                "subtext": "左 Chrome 40% ｜ 右侧工作 App 自动贴靠（⌃⌥L / ⌃⌥R）",
                "title": "ChromeSplit 一键分屏布局",
                "type": 0,
                "withspace": True,
            },
            "type": "alfred.workflow.input.scriptfilter",
            "uid": SCRIPT_FILTER_UID,
            "version": 3,
        },
        {
            "config": {
                "concurrently": False,
                "escaping": 102,
                "script": ACTION_SCRIPT,
                "scriptargtype": 1,
                "scriptfile": "",
                "type": 0,
            },
            "type": "alfred.workflow.action.script",
            "uid": ACTION_SCRIPT_UID,
            "version": 2,
        },
    ],
    "readme": "输入 split 一键切换左 Chrome (40%) + 右自动贴靠 (60%)，或输入 split restore / split 50 / split snap / split off。",
    "uidata": {
        SCRIPT_FILTER_UID: {"xpos": 120.0, "ypos": 120.0},
        ACTION_SCRIPT_UID: {"xpos": 420.0, "ypos": 120.0},
    },
    "userconfigurationconfig": [],
    "version": "1.0.0",
    "webaddress": "",
}

def main():
    os.makedirs(WORKFLOW_DIR, exist_ok=True)
    with open(os.path.join(WORKFLOW_DIR, "info.plist"), "wb") as f:
        plistlib.dump(plist_data, f)
    if len(sys.argv) > 1 and os.path.isfile(sys.argv[1]):
        shutil.copy2(sys.argv[1], os.path.join(WORKFLOW_DIR, "icon.png"))
    print(f"Installed Alfred workflow: {WORKFLOW_DIR}")

if __name__ == "__main__":
    main()
