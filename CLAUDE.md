# Moffy

状態の単一情報源は `ORG_STATE.md`。

## SNS運用の定型ルール
- SNSフォルダは **`docs/marketing/`**（標準の `marketing/sns/` ではなく、既存のこのフォルダが正）。媒体ごとの禁止表現・流儀・画像ルールは `docs/marketing/SNS_OPERATION_BRIEF.md`
- 役割：データ取得・一次分析・完成動画の最終チェックは Muse、コンテンツの企画・テロップ・ナレーション原稿・各SNSの投稿文原案は Claude Code が担当
- 対象プラットフォームは sns.yaml に記録されたものだけを扱う
- 「いつものSNS分析をして」と言われたら、まず git pull し、handoff/to-claude-code.md を読み、posts.csv と transcript.md を根拠に分析し、結果を insights/ に日付つきMarkdownで保存する
- 企画時は improvement-backlog.csv の「未反映」を必ず確認し、合う学び（対象プラットフォームが 固有／共通 かも確認）を選んで反映する。反映したらステータス更新用のメモを残す
- 分析では、プラットフォーム間で絶対数を混ぜず、率と相対評価で比べる。YouTubeの24時間値は速報値として扱う。数値の推測と事実を分けて書き、正本は posts.csv
- 横断の学びは shared/cross-app-learnings.md を参照し、出典アプリとのターゲットやプラットフォーム構成の違いを考慮して翻訳して使う
- Git：SNS作業の前は pull、後はSNSフォルダ分だけをコミットして現在のブランチへ push する。force push禁止。失敗したら報告する。報告にはブランチ名を含める
