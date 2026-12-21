# Gonerino（uYouEnhanced 同梱版）＋ 学習モード

[castdrian/Gonerino](https://github.com/castdrian/Gonerino) 1.8.10（コミット `91a1525`）をそのまま取り込み、
「**登録しているチャンネルの動画しか見られない**」学習モードを追加したものです。ライセンスは上流と同じ GPL-3.0（`LICENSE`）。

上流から無改変でコピーしたコミットと、改変したコミットを分けてあるので、`git diff` で改変箇所だけを確認できます。

## 使い方（保護者）

1. YouTube の **設定 → Gonerino → 学習モード** を開く（最初は「設定中」）。
2. **「登録チャンネル」タブ** を開き、フィードを下までスクロールする。
   表示された動画のチャンネルが「許可チャンネル」に自動で追加されていく。
   - 追加されるのは、登録チャンネルのフィード（browse ID が `FEsubscriptions` のページ）に表示された動画のチャンネルだけです。
   - チャンネルページ（browse ID はチャンネルの ID）、検索結果、再生画面のおすすめからは追加されません。
   - 最近投稿していない登録チャンネルは、フィードに出てくるまでスクロールしないと追加されません。
3. 設定に戻って **「許可チャンネル」** の件数・一覧を確認する（設定中は左スワイプで削除できます）。
4. **「設定中（ロックされていません）」** をタップ → PIN を作成すると **ロック中** になる。

ロックを解除する、PIN を変更する、許可チャンネルを全削除するには、いずれも PIN が必要です。

## ロック中の動き

| 抜け道 | 対策 |
|---|---|
| ホーム・検索・関連動画などに出る他チャンネルの動画 | Gonerino のフィードフィルタで除外（Gonerino の判定を「ブロックリストにある」から「許可リストにない」に反転） |
| リンクや共有から直接動画を開く、Shorts を開く | 再生開始時にチャンネルを確認し、許可外なら再生を止めて「見られません」画面を出す |
| 新しくチャンネル登録する | ロック中は許可チャンネルが一切増えないので、登録しても見られない |
| 別アカウントでログイン、ログアウト、シークレットモード | 許可チャンネルはアカウントではなく端末（アプリ）側に保存されるので、制限は外れない |
| Gonerino の ON/OFF ボタン・設定スイッチ | 学習モードはこれとは独立しているので、OFF にしても外れない |
| 設定画面での解除・削除 | PIN が必要 |

## 取り込み元

| 部分 | 取り込み元 |
|---|---|
| フィードの除外処理一式 | Gonerino（`FeedDataSourceAdapter.m`, `Util.m`, `Tweak.x` ほか） |
| 許可チャンネルの保存と、チャンネル名の正規化（`ChannelLookupKey`） | Gonerino `ChannelManager.m` |
| 許可チャンネル一覧の画面 | Gonerino `CustomSettings.m` の `SettingsListViewController` |
| 再生中動画のチャンネル名・ID の取得 | uYouEnhanced `Sources/uYouPlus.xm`（`UYTSafeValueForKey`, `UYTShortsStringValue`, `UYTShortsVideoDetails`） |
| 再生開始の検知 | uYouEnhanced `Sources/ForceOriginalAudioTrack.xm` と同じ `-[YTPlayerViewController playbackController:didActivateVideo:withPlaybackData:]` |
| 再生の阻止 | uYouEnhanced `Sources/uYouPatches.xm` がフックしている `-[HAMPlayerInternal play]` |
| 登録チャンネルのフィードの判定 | YouTubeHeader の `YTICommand.browseEndpoint` / `YTIBrowseEndpoint.browseId` / `YTIBrowseRequest +browseIDForSubscriptionsTab`、`navigationEndpoint` は YouTube 21.49.5 本体のクラス一覧（`YTBaseScreenViewController`） |

**新規に書いた部分**：`headers/LearningMode.h`, `sources/LearningMode.m`, `sources/LearningMode.x`（上記の流用部分を組み合わせる処理、PIN、「見られません」画面）、
`CustomSettings.m` の学習モードセクション、`Bundles/Gonerino.bundle/ja.lproj` の追加訳。

## 上流からのその他の変更

- `Makefile`：上流の `before-all`（Go で `headers/ChangelogData.h` を生成）を外し、生成済みのヘッダを同梱。
- `Tweak.x`：起動時のアップデート確認を止めた（本家 Gonerino の更新通知は、この同梱版では意味がないため）。
  ナビバーボタンのアイコンは Gonerino 自身の ON/OFF だけを表示する。

## 実機で確認が必要な点

コンパイルとリンクまでは確認済みです。
学習モードが呼ぶクラス・メソッドは、YouTube 21.49.5（復号済み IPA）本体の Objective-C クラス一覧に実在することを確認済みです
（`YTBrowseViewController` → `YTBaseScreenViewController -navigationEndpoint`、`YTICommand -browseEndpoint`、`YTIBrowseEndpoint browseId`、
`YTPlayerViewController -activeVideo` → `YTSingleVideoController -playerItem` → `MLHAMPlayerItem -video` → `MLVideo -videoDetails` → `YTIVideoDetails author / channelId`、
`HAMPlayerInternal -play`、Gonerino のフィード用フック `ELMCellNode` / `ASCollectionView` / `YTAsyncCollectionView` / `ASCollectionNode`）。
YouTube 本体の動作に依存する次の点は、実機での確認が必要です。

- 「登録チャンネル」タブで許可チャンネルが増えるか（Gonerino がそのフィードの動画からチャンネル名を取れているか）
- Gonerino のスイッチを ON にすると「登録チャンネル」タブが真っ白になる（実機で確認済みの症状。原因は未特定）
- 許可外の動画で「見られません」画面が出て、音声も止まるか（メインプレイヤーの一時停止 API はヘッダに無いため、`-play` を止める方式）
- Shorts でも同じ画面が出るか
- チャンネル名が取れなかった動画は、フィードでは隠さず、再生時にも 1.5 秒待っても名前が取れなければ通す（何も見られなくなるのを避けるため）
