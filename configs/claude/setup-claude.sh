#!/bin/bash

# Claude Code の初期セットアップスクリプト（skills, agents, hooks, settings）

set -euo pipefail

# 色付き出力用の変数
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# パスの定義
CLAUDE_DIR="$HOME/.claude"
SKILLS_LINK="$CLAUDE_DIR/skills"
AGENTS_LINK="$CLAUDE_DIR/agents"
HOOKS_LINK="$CLAUDE_DIR/hooks"
SETTINGS_LINK="$CLAUDE_DIR/settings.json"
DOTFILES_CLAUDE="$(cd "$(dirname "$0")" && pwd)"
DOTFILES_SKILLS="$DOTFILES_CLAUDE/skills"
DOTFILES_AGENTS="$DOTFILES_CLAUDE/agents"
DOTFILES_HOOKS="$DOTFILES_CLAUDE/hooks"
DOTFILES_SETTINGS="$DOTFILES_CLAUDE/settings.json"

echo -e "${GREEN}Claude Code のセットアップを開始します...${NC}"

# シンボリックリンク作成用の関数
create_symlink() {
    local LINK_PATH=$1
    local TARGET_PATH=$2
    local LINK_NAME=$3

    # -e はリンク先の無い symlink で偽になるので -L も見る
    if [ -L "$LINK_PATH" ] || [ -e "$LINK_PATH" ]; then
        if [ -L "$LINK_PATH" ]; then
            # シンボリックリンクの場合
            CURRENT_TARGET=$(readlink "$LINK_PATH")
            if [ "$CURRENT_TARGET" = "$TARGET_PATH" ]; then
                echo -e "${GREEN}✓ $LINK_NAME は既に正しく設定されています${NC}"
                return 0
            else
                echo -e "${YELLOW}既存の $LINK_NAME シンボリックリンクを削除しています...${NC}"
                rm "$LINK_PATH"
            fi
        else
            # 実際のディレクトリまたはファイルの場合
            echo -e "${RED}警告: $LINK_PATH が既に存在します（シンボリックリンクではありません）。${NC}"
            echo "バックアップを作成してから続行します。"
            BACKUP_NAME="${LINK_PATH}.backup.$(date +%Y%m%d_%H%M%S)"
            mv "$LINK_PATH" "$BACKUP_NAME"
            echo -e "${YELLOW}バックアップ先: $BACKUP_NAME${NC}"
        fi
    fi

    # シンボリックリンクを作成
    echo -e "${YELLOW}$LINK_NAME のシンボリックリンクを作成しています...${NC}"
    ln -s "$TARGET_PATH" "$LINK_PATH"
    echo -e "${GREEN}✓ $LINK_NAME を設定しました${NC}"
    echo -e "${GREEN}  $LINK_PATH -> $TARGET_PATH${NC}"
}

# 1. dotfiles のファイルが存在するか確認
if [ ! -f "$DOTFILES_SETTINGS" ]; then
    echo -e "${RED}エラー: $DOTFILES_SETTINGS が見つかりません。${NC}"
    echo "dotfiles が正しくクローンされているか確認してください。"
    exit 1
fi

if [ ! -d "$DOTFILES_SKILLS" ]; then
    echo -e "${RED}エラー: $DOTFILES_SKILLS が見つかりません。${NC}"
    echo "dotfiles が正しくクローンされているか確認してください。"
    exit 1
fi

if [ ! -d "$DOTFILES_AGENTS" ]; then
    echo -e "${RED}エラー: $DOTFILES_AGENTS が見つかりません。${NC}"
    echo "dotfiles が正しくクローンされているか確認してください。"
    exit 1
fi

if [ ! -d "$DOTFILES_HOOKS" ]; then
    echo -e "${RED}エラー: $DOTFILES_HOOKS が見つかりません。${NC}"
    echo "dotfiles が正しくクローンされているか確認してください。"
    exit 1
fi

# 2. 必要なディレクトリを作成
if [ ! -d "$CLAUDE_DIR" ]; then
    echo -e "${YELLOW}.claude ディレクトリを作成しています...${NC}"
    mkdir -p "$CLAUDE_DIR"
fi

# 3. ~/.claude/ 直下の壊れた symlink のうち dotfiles を指していたものを掃除
#    (再実行時に消えた target への dangling link を除去する。冎等的に安全)
#    dotfiles 外を指す dangling は他の setup script が管理している可能性があるので
#    残して警告のみ (setup-claude.sh の管理外の symlink を silent 削除しない)
while IFS= read -r dangling; do
    target=$(readlink "$dangling" 2>/dev/null || echo '')
    case "$target" in
        "$DOTFILES_CLAUDE"/*|"$DOTFILES_CLAUDE")
            echo -e "${YELLOW}壊れた symlink を削除しています: $dangling -> $target${NC}"
            # set -e 下で race による unlink 失敗が setup 全体を中断しないよう || true
            unlink "$dangling" 2>/dev/null || true
            ;;
        *)
            echo -e "${YELLOW}警告: 壊れた symlink (dotfiles 外) を残しています: $dangling -> $target${NC}"
            ;;
    esac
done < <(find "$CLAUDE_DIR" -maxdepth 1 -type l ! -exec test -e {} \; -print 2>/dev/null)

# 4. シンボリックリンクを作成
create_symlink "$SKILLS_LINK" "$DOTFILES_SKILLS" "skills"
create_symlink "$AGENTS_LINK" "$DOTFILES_AGENTS" "agents"
create_symlink "$HOOKS_LINK" "$DOTFILES_HOOKS" "hooks"
create_symlink "$SETTINGS_LINK" "$DOTFILES_SETTINGS" "settings.json"

# statusline.sh: 個別ファイルのシンボリックリンク
create_symlink "$CLAUDE_DIR/statusline.sh" "$DOTFILES_CLAUDE/statusline.sh" "statusline.sh"
chmod +x "$DOTFILES_CLAUDE/statusline.sh"

# CLAUDE.md: グローバル指示ファイル
create_symlink "$CLAUDE_DIR/CLAUDE.md" "$DOTFILES_CLAUDE/CLAUDE.md" "CLAUDE.md"

# pull_request_template.md: リポジトリの PR テンプレートで足りないときの既定（CLAUDE.md から参照）
create_symlink "$CLAUDE_DIR/pull_request_template.md" "$DOTFILES_CLAUDE/pull_request_template.md" "pull_request_template.md"

# issue_templates: リポジトリの Issue テンプレートで足りないときの既定（CLAUDE.md から参照）
create_symlink "$CLAUDE_DIR/issue_templates" "$DOTFILES_CLAUDE/issue_templates" "issue_templates"

# 5. 確認と完了メッセージ
echo
echo -e "${GREEN}✓ セットアップが完了しました！${NC}"
echo -e "${GREEN}Claude Code でカスタムコマンド、スキル、設定が使用できるようになりました。${NC}"
