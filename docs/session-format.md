# セッションフォルダの形式

文字起こしちゃんは、録音1回につきフォルダを1つ作ります。このページは、そのフォルダをほかのツールから読む人のための仕様です。要約の作成、古い録音の整理、録音中の発言の読み取りなどを想定しています。

置き場は `~/Library/Application Support/LiveTranslator/Sessions/` で、フォルダ名は録音を始めた時刻（`2026-11-30_14-00-05`、Macのタイムゾーン）です。アプリの名前は変わりましたが、既存の録音を読めるように置き場の名前は変えていません。

## 形式の版

フォルダの直下の `format-version.txt` に、形式の版を整数で書きます。このページが説明しているのは版 2 です。ファイルの名前や行の形を、読む側の修正が要る形で変えるときに版を上げます。項目やイベントの種類が増えるだけのときは上げないので、読む側は知らない項目と種類を読み飛ばしてください。

`format-version.txt` が無いフォルダは版 1（v1.7.0 以前）です。版 1 との違いは、このページの最後にまとめています。

## ファイルの一覧

| ファイル | 内容 | 書かれる時期 |
|---|---|---|
| `format-version.txt` | 形式の版 | 開始時 |
| `mode.txt` | 録音のモード。`japanese`・`inPerson`・`englishTranslation`・`inPersonEnglish` のどれか | 開始時 |
| `title.txt` | 会議のタイトル。開始時は「音声セッション」で、停止後に内容から付け直します | 開始時と停止後 |
| `title-version.txt` | タイトルの付け方の版。古い付け方のタイトルをアプリが付け直すための目印 | 停止後 |
| `transcript.jsonl` | 確定した発言。1行に1発言 | 発言が確定するたびに追記 |
| `transcript.md` | 人が読むための文字起こしと要約 | 録音中は約10秒おき、停止時に完成 |
| `events.jsonl` | 認識の途中経過と、録音中に起きた出来事 | 起きるたびに追記 |
| `audio-self.m4a`・`audio-others.m4a` | 自分の声と相手の声（`japanese` モード） | 録音中 |
| `audio.m4a` | 1本にまとめた音声（それ以外のモード） | 録音中 |
| `screenshots/` | 会議のウィンドウの画面記録 | 画面が変化したとき |
| `screens/display-N/` | ディスプレイごとの全体の画面記録 | 画面が変化したとき |

対面のモード（`inPerson`・`inPersonEnglish`）では、画面記録の2つのフォルダは作りません。

## transcript.jsonl

確定した発言を、確定した順に1行ずつ足していきます。録音中でも最後の行まで読めます。

```json
{"at":"2026-11-30T05:00:12Z","language":"ja","speaker":"others","start":12.3,"text":"それでは始めます。"}
{"at":"2026-11-30T05:00:20Z","language":"en","text":"Let's get started."}
{"at":"2026-11-30T05:00:21Z","language":"ja","text":"始めましょう。","source":"Let's get started."}
```

| 項目 | 内容 |
|---|---|
| `at` | 発言が確定した時刻（UTC） |
| `language` | `ja` か `en` |
| `text` | 発言の本文 |
| `speaker` | `me`（自分）か `others`（相手）。話者を分けて録る `japanese` モードだけに付きます |
| `start` | 録音の先頭から数えた、発言の始まりの秒数。認識エンジンが返さなかった発言には付きません |
| `source` | 翻訳した行だけに付く、元の英文 |

自分と相手は別々に認識するので、行の順番は話した順と前後することがあります。話した順に並べるときは `start` で並べ替えてください。英語のモードでは、英語の行のあとに、その翻訳の日本語の行が続きます。

## transcript.md

見出しは `## English`、`## 日本語`、`## 直近5分の要約` の3つで、この並びは変えません。録音中は書き直しが約10秒遅れることがあるので、録音中の最新の発言は `transcript.jsonl` で読んでください。停止の記録（下の `session_stopped`）があれば、最後まで書き切ってあります。

## events.jsonl

1行に1つの出来事を足していきます。

```json
{"timestamp":"2026-11-30T05:00:12Z","type":"recognition","payload":{"text":"それでは始めます。","final":"true","speaker":"others"}}
```

`payload` の値はすべて文字列です。よく使う種類は次のとおりです。

| `type` | 内容 |
|---|---|
| `session_started` | 録音の開始 |
| `recognition` | 認識結果。`final` が `true` なら確定した1発言で、`false` は認識の途中の同じ発言です |
| `translation` | 英語から日本語への翻訳。`source` と `target` |
| `summary` | 直近5分の要約 |
| `screen_capture_target` | 会議のウィンドウの画面記録が、何を撮っているか |
| `full_screen_capture_displays` | ディスプレイ全体の画面記録が、どの画面を撮っているか |
| `recognition_lag` | 音声と認識結果の時間差（約1分ごと） |
| `session_stopped` | 録音の停止。この行があれば、フォルダの中身はもう変わりません |

このほかに、マイクや音声の取り込みのつなぎ直し、エラーなどを記録する種類があります。種類は増えることがあります。

## 画面記録のフォルダ

`screenshots/` と `screens/display-N/` は同じ形です。

- 画像は `000012_0000345000ms.jpg` の名前で、前半が通し番号、後半が録音の先頭から数えたミリ秒です
- `index.jsonl` は画像1枚につき1行で、`capturedAt`（撮影時刻）、`elapsedMilliseconds`、`file` を持ちます
- `timeline.md` は停止時に作る一覧で、画像を時刻順に並べてあります

## 版 1 との違い

- `transcript.jsonl` と `format-version.txt` が増えました
- `transcript.md` は、認識結果のたびではなく約10秒おきに書き直します
- 英語のモードの `recognition` の `text` は、会議の全文ではなくその発言だけになりました
- `screenshots/` は毎秒の全保存をやめ、画面が変化したときだけ保存します。`representatives.jsonl` は作らず、`index.jsonl` の `representative` の項目も無くなりました
