#!/usr/bin/env bash
set -euo pipefail

# Zero-token incremental scanner comparing macOS Veyo repo (../veyo)
# against the last synced commit recorded in PARITY_BACKLOG.md.
#
# Usage:
#   ./scripts/sync_diff.sh                     # Scan commits since last_synced_mac_commit (or latest 25 if uninitialized)
#   ./scripts/sync_diff.sh --recent 15         # Force scanning latest N commits
#   ./scripts/sync_diff.sh --mac-repo /path    # Override macOS repo path
#   ./scripts/sync_diff.sh --mark-synced       # Update PARITY_BACKLOG.md with current macOS HEAD

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOBILE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BACKLOG_FILE="$MOBILE_ROOT/PARITY_BACKLOG.md"
MAC_REPO="$MOBILE_ROOT/../veyo"
RECENT_LIMIT=25
FORCE_RECENT=0
MARK_SYNCED=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac-repo)
      MAC_REPO="$2"
      shift 2
      ;;
    --recent)
      RECENT_LIMIT="$2"
      FORCE_RECENT=1
      shift 2
      ;;
    --mark-synced)
      MARK_SYNCED=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ ! -d "$MAC_REPO/.git" ]]; then
  echo "ERROR: macOS repo not found at $MAC_REPO" >&2
  echo "Pass --mac-repo <path> to specify the Veyo macOS repository." >&2
  exit 1
fi

MAC_HEAD="$(git -C "$MAC_REPO" rev-parse --short HEAD)"
MAC_HEAD_DATE="$(git -C "$MAC_REPO" log -1 --format=%cs HEAD)"

if [[ "$MARK_SYNCED" -eq 1 ]]; then
  if [[ ! -f "$BACKLOG_FILE" ]]; then
    echo "ERROR: $BACKLOG_FILE not found." >&2
    exit 1
  fi
  python3 - "$BACKLOG_FILE" "$MAC_HEAD" "$MAC_HEAD_DATE" << 'PY'
import re, sys
from pathlib import Path

path = Path(sys.argv[1])
commit = sys.argv[2]
date = sys.argv[3]
text = path.read_text(encoding="utf-8")
text = re.sub(
    r"(- \*\*上次已扫描 macOS Commit\*\*: )`[^`]+`",
    rf"\1`{commit}`",
    text,
    count=1,
)
text = re.sub(
    r"(- \*\*上次扫描日期\*\*: )`[^`]+`",
    rf"\1`{date}`",
    text,
    count=1,
)
path.write_text(text, encoding="utf-8")
print(f"Updated PARITY_BACKLOG.md -> macOS commit {commit} ({date})")
PY
  exit 0
fi

LAST_COMMIT="uninitialized"
if [[ -f "$BACKLOG_FILE" ]]; then
  EXTRACTED="$(sed -nE 's/^- \*\*上次已扫描 macOS Commit\*\*: `([^`]+)`.*/\1/p' "$BACKLOG_FILE" | head -n 1 || true)"
  if [[ -n "$EXTRACTED" ]]; then
    LAST_COMMIT="$EXTRACTED"
  fi
fi

echo "=== Veyo Mac -> Mobile 增量扫描 ==="

USE_RANGE=0
if [[ "$FORCE_RECENT" -eq 0 && "$LAST_COMMIT" != "uninitialized" ]]; then
  if git -C "$MAC_REPO" cat-file -e "${LAST_COMMIT}^{commit}" 2>/dev/null; then
    USE_RANGE=1
  fi
fi

if [[ "$USE_RANGE" -eq 1 ]]; then
  COUNT="$(git -C "$MAC_REPO" rev-list --count --no-merges "${LAST_COMMIT}..HEAD")"
  echo "基准: ${LAST_COMMIT} -> 最新: ${MAC_HEAD} (${MAC_HEAD_DATE}, 共 ${COUNT} 条新提交)"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "无新增提交，两端基准已对齐。"
    exit 0
  fi
  echo ""
  echo "[新增提交（最多显示 30 条）]"
  git -C "$MAC_REPO" log --oneline --no-merges -n 30 "${LAST_COMMIT}..HEAD"

  echo ""
  echo "[改动文件概览（Top 15）]"
  git -C "$MAC_REPO" diff --stat "${LAST_COMMIT}..HEAD" | head -n 15

  echo ""
  echo "[协议/模型字段变更预警]"
  CHANGED_MODELS="$(git -C "$MAC_REPO" diff --name-only "${LAST_COMMIT}..HEAD" | grep -E 'GradeSettings|PhotoPreset|VeyoProject|LANSync|ColorTools|LensCorrection|WhiteBalance' || true)"
  if [[ -n "$CHANGED_MODELS" ]]; then
    echo "$CHANGED_MODELS" | sed 's/^/! /'
  else
    echo "无核心调色/同步协议模型变动。"
  fi
else
  echo "基准: 首次扫描 -> 最新: ${MAC_HEAD} (${MAC_HEAD_DATE}, 展示最近 ${RECENT_LIMIT} 条提交)"
  echo ""
  echo "[最近提交]"
  git -C "$MAC_REPO" log --oneline --no-merges -n "$RECENT_LIMIT" HEAD
  echo ""
  echo "提示：首轮分诊完成后可运行 ./scripts/sync_diff.sh --mark-synced 锁定基准 Commit。"
fi
