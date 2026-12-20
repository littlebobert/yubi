#!/usr/bin/env swift
// Renders the setup guides that play picture in picture while someone follows a setup
// step in another app: adding the Shortcut and choosing it for the Action Button, and
// turning on the Sasu keyboard. Made the way Karui's are (its script of the same name).
// The first card is what the setup screen shows: step 1, silent, with no hint. Then one
// card per step done outside Sasu, each with the screen it happens on, zoomed in on what
// to tap, and a spoken line. The player pauses at the end of each card, so where each
// starts is written to `guide-timings.json` beside the videos, which `SetupGuideVideo`
// in the app reads.
//
//     swift Scripts/make-setup-guide-video.swift
//     GUIDES=keyboard LANGUAGES=en,ja swift Scripts/make-setup-guide-video.swift   # just these
//
// Writes Sasu/SetupGuide/<name>-guide-<language>.mp4 and guide-timings.json.
//
// A line recorded by a person goes in `SetupGuideNarration/<language>/<guide>-<step>.m4a`,
// as in `SetupGuideNarration/en/shortcut-2.m4a`. The rest of the speech comes from
// ElevenLabs, with the key from `ELEVENLABS_API_KEY` in the environment, and is mixed in
// with `ffmpeg`. Each line is kept in `build/setup-guide-narration`, so
// running this again only asks for lines that changed.
//
// The screens are `SetupGuideScreens/<language>/`, from the iPhone 18 Pro simulator set to
// that language. What to ring is found by the text on screen, with Vision; a target that
// isn't there stops the script.

import AVFoundation
import AppKit
import CryptoKit
import Vision

struct Guide {
    let name: String
    let language: String
    let steps: [String]
    /// What the voice says for each step, fuller than the card. The first is never spoken.
    let spoken: [String]
    /// "Step 2 of 6"
    let stepLabel: (Int, Int) -> String
    /// Under each step, since the floating window pauses on it.
    let hint: String
    /// The first step, like tapping a link, happens in Sasu itself.
    let stepsInSasu = 1
}

let guides = [
    Guide(
        name: "shortcut",
        language: "en",
        steps: [
            "Tap Add the Shortcut below",
            "Tap Add Shortcut",
            "Open Settings, then Action Button",
            "Swipe to Shortcut, then tap Choose a Shortcut",
            "Choose Analyze Image with Sasu",
            "Go back to Sasu",
        ],
        spoken: [
            "",
            "Tap Add Shortcut. It's ready made: it takes a screenshot and hands it to Sasu.",
            "Open the Settings app, then tap Action Button. If your iPhone doesn't have one, look in Accessibility, then Touch, for Back Tap, and choose the shortcut there.",
            "Swipe sideways until you reach Shortcut, then tap Choose a Shortcut.",
            "Choose Analyze Image with Sasu. If you don't see it, search for Sasu.",
            "That's it. From now on, press and hold the Action Button in any app, and Sasu translates the screen. Now go back to Sasu.",
        ],
        stepLabel: { "Step \($0) of \($1)" },
        hint: "Tap play for the next step"
    ),
    Guide(
        name: "shortcut",
        language: "ja",
        steps: [
            "下の「ショートカットを\n追加」をタップ",
            "「ショートカットを追加」\nをタップ",
            "「設定」を開き、\n「アクションボタン」へ",
            "「ショートカット」まで\nスワイプし、\n「ショートカットを選択」",
            "「Analyze Image\nwith Sasu」を選ぶ",
            "Sasuに戻る",
        ],
        spoken: [
            "",
            "「ショートカットを追加」をタップします。スクリーンショットを撮ってSasuに渡す、できあがったショートカットです。",
            "「設定」アプリを開き、「アクションボタン」をタップします。アクションボタンがないiPhoneでは、「アクセシビリティ」の「タッチ」にある「背面タップ」で、このショートカットを選びます。",
            "「ショートカット」が出るまで横にスワイプし、「ショートカットを選択」をタップします。",
            "「Analyze Image with Sasu」を選びます。見つからないときは、Sasuで検索してください。",
            "これで完了です。どのアプリでもアクションボタンを長押しすると、Sasuが画面を翻訳します。Sasuに戻りましょう。",
        ],
        stepLabel: { "ステップ \($0) / \($1)" },
        hint: "再生をタップすると次のステップへ"
    ),
    Guide(
        name: "shortcut",
        language: "ko",
        steps: [
            "아래의 ‘단축어 추가’\n탭하기",
            "‘단축어 추가’ 탭하기",
            "설정을 열고\n동작 버튼 탭하기",
            "‘단축어’까지\n쓸어 넘긴 다음\n‘단축어 선택’ 탭하기",
            "‘Analyze Image\nwith Sasu’ 선택하기",
            "Sasu로 돌아가기",
        ],
        spoken: [
            "",
            "단축어 추가를 탭하세요. 스크린샷을 찍어 Sasu에 전달하는, 미리 만들어 둔 단축어입니다.",
            "설정 앱을 열고 동작 버튼을 탭하세요. 동작 버튼이 없는 iPhone이라면 손쉬운 사용의 터치에 있는 뒷면 탭에서 이 단축어를 선택하세요.",
            "단축어가 나올 때까지 옆으로 쓸어 넘긴 다음, 단축어 선택을 탭하세요.",
            "Analyze Image with Sasu를 선택하세요. 보이지 않으면 Sasu를 검색하세요.",
            "이제 끝났습니다. 어느 앱에서든 동작 버튼을 길게 누르면 Sasu가 화면을 번역합니다. Sasu로 돌아가세요.",
        ],
        stepLabel: { "\($0)/\($1)단계" },
        hint: "재생을 탭하면 다음 단계로"
    ),
    Guide(
        name: "shortcut",
        language: "zh-Hans",
        steps: [
            "轻点下方的\n“添加快捷指令”",
            "轻点“添加快捷指令”",
            "打开“设置”，\n轻点“操作按钮”",
            "滑动到“快捷指令”，\n轻点“选取快捷指令”",
            "选择“Analyze Image\nwith Sasu”",
            "返回 Sasu",
        ],
        spoken: [
            "",
            "轻点“添加快捷指令”。这是做好的快捷指令，它会截屏并交给 Sasu。",
            "打开“设置”，轻点“操作按钮”。如果你的 iPhone 没有操作按钮，请在“无障碍”的“触控”里找到“轻点背面”，并在那里选择这个快捷指令。",
            "左右滑动，直到出现“快捷指令”，然后轻点“选取快捷指令”。",
            "选择“Analyze Image with Sasu”。如果没有看到，请搜索 Sasu。",
            "完成了。以后在任何 App 中按住操作按钮，Sasu 就会翻译屏幕内容。现在返回 Sasu。",
        ],
        stepLabel: { "第 \($0) 步，共 \($1) 步" },
        hint: "轻点播放键，查看下一步"
    ),
    Guide(
        name: "shortcut",
        language: "zh-Hant",
        steps: [
            "點一下下方的\n「加入捷徑」",
            "點一下「加入捷徑」",
            "打開「設定」，\n點一下「動作按鈕」",
            "滑到「捷徑」，\n點一下「選擇捷徑」",
            "選擇「Analyze Image\nwith Sasu」",
            "返回 Sasu",
        ],
        spoken: [
            "",
            "點一下「加入捷徑」。這是做好的捷徑，它會截圖並交給 Sasu。",
            "打開「設定」，點一下「動作按鈕」。如果你的 iPhone 沒有動作按鈕，請在「輔助使用」的「觸控」裡找到「背面輕點」，並在那裡選擇這個捷徑。",
            "左右滑動，直到出現「捷徑」，然後點一下「選擇捷徑」。",
            "選擇「Analyze Image with Sasu」。如果沒有看到，請搜尋 Sasu。",
            "完成了。以後在任何 App 中按住動作按鈕，Sasu 就會翻譯螢幕內容。現在返回 Sasu。",
        ],
        stepLabel: { "第 \($0) 步，共 \($1) 步" },
        hint: "點一下播放鍵，查看下一步"
    ),
    Guide(
        name: "keyboard",
        language: "en",
        steps: [
            "Tap Open Settings below",
            "Tap Keyboards",
            "Turn on Sasu Keyboard",
            "Turn on Allow Full Access, then tap Allow",
            "Go back to Sasu",
        ],
        spoken: [
            "",
            "Tap Keyboards.",
            "Turn on Sasu Keyboard.",
            "Turn on Allow Full Access, then tap Allow. Sasu needs it to reach the translation service. The warning covers everything you type, but the Sasu keyboard only sends text you select and ask it to translate.",
            "That's it. To translate something you've written, select it, hold the globe key, and choose Sasu. Now go back to Sasu.",
        ],
        stepLabel: { "Step \($0) of \($1)" },
        hint: "Tap play for the next step"
    ),
    Guide(
        name: "keyboard",
        language: "ja",
        steps: [
            "下の「設定を開く」\nをタップ",
            "「キーボード」\nをタップ",
            "「Sasu Keyboard」\nをオン",
            "「フルアクセスを許可」\nをオンにして、\n「許可」をタップ",
            "Sasuに戻る",
        ],
        spoken: [
            "",
            "「キーボード」をタップします。",
            "「Sasu Keyboard」をオンにします。",
            "「フルアクセスを許可」をオンにして、「許可」をタップします。翻訳サービスにつなぐために必要です。入力した内容すべてについての警告が出ますが、Sasuのキーボードが送るのは、選択して翻訳を頼んだテキストだけです。",
            "これで完了です。書いた文章を翻訳するには、文章を選択し、地球儀キーを長押しして、Sasuを選びます。Sasuに戻りましょう。",
        ],
        stepLabel: { "ステップ \($0) / \($1)" },
        hint: "再生をタップすると次のステップへ"
    ),
    Guide(
        name: "keyboard",
        language: "ko",
        steps: [
            "아래의 ‘설정 열기’\n탭하기",
            "‘키보드’ 탭하기",
            "‘Sasu Keyboard’\n켜기",
            "‘전체 접근 허용’을\n켠 다음\n‘허용’ 탭하기",
            "Sasu로 돌아가기",
        ],
        spoken: [
            "",
            "키보드를 탭하세요.",
            "Sasu Keyboard를 켜세요.",
            "전체 접근 허용을 켠 다음 허용을 탭하세요. 번역 서비스에 연결하는 데 필요합니다. 입력하는 모든 내용에 대한 경고가 나오지만, Sasu 키보드는 선택해서 번역을 요청한 텍스트만 보냅니다.",
            "이제 끝났습니다. 쓴 글을 번역하려면 글을 선택하고 지구본 키를 길게 누른 다음 Sasu를 선택하세요. Sasu로 돌아가세요.",
        ],
        stepLabel: { "\($0)/\($1)단계" },
        hint: "재생을 탭하면 다음 단계로"
    ),
    Guide(
        name: "keyboard",
        language: "zh-Hans",
        steps: [
            "轻点下方的\n“打开设置”",
            "轻点“键盘”",
            "打开“Sasu Keyboard”",
            "打开“允许完全访问”，\n然后轻点“允许”",
            "返回 Sasu",
        ],
        spoken: [
            "",
            "轻点“键盘”。",
            "打开“Sasu Keyboard”。",
            "打开“允许完全访问”，然后轻点“允许”。Sasu 需要它来连接翻译服务。警告说的是你输入的所有内容，但 Sasu 键盘只会发送你选中并要求翻译的文本。",
            "完成了。要翻译你写的内容，请选中它，按住地球键，然后选择 Sasu。现在返回 Sasu。",
        ],
        stepLabel: { "第 \($0) 步，共 \($1) 步" },
        hint: "轻点播放键，查看下一步"
    ),
    Guide(
        name: "keyboard",
        language: "zh-Hant",
        steps: [
            "點一下下方的\n「打開設定」",
            "點一下「鍵盤」",
            "打開「Sasu Keyboard」",
            "打開「允許完整取用」，\n然後點一下「允許」",
            "返回 Sasu",
        ],
        spoken: [
            "",
            "點一下「鍵盤」。",
            "打開「Sasu Keyboard」。",
            "打開「允許完整取用」，然後點一下「允許」。Sasu 需要它來連接翻譯服務。警告說的是你輸入的所有內容，但 Sasu 鍵盤只會傳送你選取並要求翻譯的文字。",
            "完成了。要翻譯你寫的內容，請選取它，按住地球鍵，然後選擇 Sasu。現在返回 Sasu。",
        ],
        stepLabel: { "第 \($0) 步，共 \($1) 步" },
        hint: "點一下播放鍵，查看下一步"
    ),
]

/// Said after the first spoken card only: how to move through the rest.
let spokenPlayHint = [
    "en": "This window stays with you. When you've finished a step, tap play in this window to hear the next one.",
    "ja": "このウインドウは表示されたままになります。ステップが終わったら、このウインドウの再生ボタンをタップすると、次のステップに進みます。",
    "ko": "이 창은 계속 떠 있습니다. 한 단계를 마치면 이 창의 재생 버튼을 탭하세요. 다음 단계를 안내해 드립니다.",
    "zh-Hans": "这个窗口会一直显示。完成一步后，轻点这个窗口里的播放键，就能听到下一步。",
    "zh-Hant": "這個視窗會一直顯示。完成一步後，點一下這個視窗裡的播放鍵，就能聽到下一步。",
]

/// ElevenLabs voice IDs: Katie, Sakura and Yooni, as in Karui's guides, then Ladaisy
/// (standard Mandarin) and Tiffy (Taiwanese Mandarin).
let voices = [
    "en": "m4hBEimiy2ffkQ0hHMVD", "ja": "gHBfNp2PWSyFgpPlzCOd", "ko": "n2fbxG88jqAoaVPUy3IG",
    "zh-Hans": "8RCmdqih4CKjJ7Bd3ZxT", "zh-Hant": "1AKkSX7KMPHIWuz76m0n",
]
let speechModel = "eleven_multilingual_v2"
/// Steadier than the default, and the same seed every time, so a voice says the same
/// word the same way from one line to the next.
let voiceStability = 0.75
let voiceSimilarity = 0.75
let speechSeed = 7
/// How to spell "Sasu" for a voice; the cards keep "Sasu".
let spokenSasu = ["en": "Sassoo", "ja": "サス", "ko": "사스", "zh-Hans": "Sasu", "zh-Hant": "Sasu"]
/// "Step 3", said aloud: the card's "of 6" only slows the voice down.
let spokenStep: [String: (Int) -> String] = [
    "en": { "Step \($0)" }, "ja": { "ステップ\($0)" }, "ko": { "\($0)단계" },
    "zh-Hans": { "第\($0)步" }, "zh-Hant": { "第\($0)步" },
]

// MARK: Screenshots

/// What a screenshot zooms in on and rings, found by the text the screen shows.
enum Target {
    /// Text on screen, by language; "*" for text every language shares, like a name.
    case text([String: String])
    /// The switch at the end of the row with this text.
    case rowEnd([String: String])
}

struct Shot {
    /// `SetupGuideScreens/<language>/<screen>.jpg`
    let screen: String
    let target: Target
}

/// The screens each step happens on, by guide and step (from 0). A step can show a few in
/// turn, sharing its card's time; one without any keeps the text-only card.
let shots: [String: [Int: [Shot]]] = [
    "shortcut": [
        1: [Shot(screen: "shortcut-add", target: .text(["en": "Add Shortcut", "ja": "ショートカットを追加", "ko": "단축어 추가", "zh-Hans": "添加快捷指令", "zh-Hant": "加入捷徑"]))],
        2: [Shot(screen: "action-settings", target: .text(["en": "Action Button", "ja": "アクションボタン", "ko": "동작 버튼", "zh-Hans": "操作按钮", "zh-Hant": "動作按鈕"]))],
        3: [Shot(screen: "action-shortcut", target: .text(["en": "Choose a Shortcut", "ja": "ショートカットを選択", "ko": "단축어 선택", "zh-Hans": "选取快捷指令", "zh-Hant": "選擇捷徑"]))],
        4: [Shot(screen: "action-choose", target: .text(["*": "Analyze Image"]))],
    ],
    "keyboard": [
        1: [Shot(screen: "keyboard-page", target: .text(["en": "Keyboards", "ja": "キーボード", "ko": "키보드", "zh-Hans": "键盘", "zh-Hant": "鍵盤"]))],
        2: [Shot(screen: "keyboard-off", target: .rowEnd(["*": "Sasu Keyboard"]))],
        3: [
            Shot(screen: "keyboard-access", target: .rowEnd(["en": "Allow Full Access", "ja": "フルアクセスを許可", "ko": "전체 접근 허용", "zh-Hans": "允许完全访问", "zh-Hant": "允許完整取用"])),
            Shot(screen: "keyboard-allow", target: .text(["en": "Allow", "ja": "許可", "ko": "허용", "zh-Hans": "允许", "zh-Hant": "允許"])),
        ],
    ],
]

/// A screenshot with where to ring, from its top left, in fractions of its size.
struct LoadedShot {
    let image: CGImage
    let target: CGRect
}

let recognitionLanguages = ["en": "en-US", "ja": "ja-JP", "ko": "ko-KR", "zh-Hans": "zh-Hans", "zh-Hant": "zh-Hant"]

/// The screens for one step, loaded, with their targets found; empty for a step with
/// none, or a language without screenshots yet. A target that can't be found stops
/// the script, rather than ringing the wrong thing.
func loadShots(step: Int, of guide: Guide) throws -> [LoadedShot] {
    guard let specs = shots[guide.name]?[step] else { return [] }
    let language = guide.language
    return try specs.map { spec in
        let url = root.appendingPathComponent("SetupGuideScreens/\(language)/\(spec.screen).jpg")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "make-setup-guide-video", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Missing screenshot \(url.path)",
            ])
        }
        func text(_ byLanguage: [String: String]) throws -> String {
            guard let text = byLanguage[language] ?? byLanguage["*"] else {
                throw NSError(domain: "make-setup-guide-video", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "\(spec.screen): no \(language) text to look for",
                ])
            }
            return text
        }
        let lines = try recognizedLines(in: image, language: language)
        /// With `exact`, a line that is just the text wins over one that only contains
        /// it, like Japanese "アプリ" over the description above it that mentions apps.
        func find(_ needle: String) throws -> CGRect {
            let candidates = lines.filter { $0.string.trimmingCharacters(in: .whitespaces) == needle } + lines
            guard let box = candidates.lazy.compactMap({ line -> CGRect? in
                guard let range = line.string.range(of: needle),
                      let box = try? line.boundingBox(for: range)?.boundingBox else { return nil }
                return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            }).first else {
                throw NSError(domain: "make-setup-guide-video", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: "\(language)/\(spec.screen): “\(needle)” isn't on screen. It reads: "
                        + lines.map(\.string).joined(separator: " | "),
                ])
            }
            return box
        }
        let target: CGRect
        switch spec.target {
        case .text(let byLanguage):
            target = try find(text(byLanguage))
        case .rowEnd(let byLanguage):
            let row = try find(text(byLanguage))
            let height = max(row.height * 1.9, 0.035)
            target = CGRect(x: 0.72, y: row.midY - height / 2, width: 0.24, height: height)
        }
        return LoadedShot(image: image, target: target)
    }
}

/// The lines of text Vision reads on a screenshot, top to bottom.
func recognizedLines(in image: CGImage, language: String) throws -> [VNRecognizedText] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = [recognitionLanguages[language] ?? "en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? [])
        .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        .compactMap { $0.topCandidates(1).first }
}

let size = CGSize(width: 1280, height: 720)
// Enough for the screenshots' zoom to move smoothly. Cards hold still most of the
// time, which costs the encoder next to nothing.
let framesPerSecond: Int32 = 24
/// Where the screenshot sits on a card that has one, phone-shaped; the text takes
/// the rest.
let screenPanel = CGRect(x: 60, y: 40, width: 400, height: 640)
/// How long a screenshot shows the whole screen before zooming in, how long the zoom
/// takes, and how long the ring then takes to appear.
let wideHold = 0.5
let zoomDuration = 0.9
let ringFade = 0.25
/// Zoomed in, the panel shows this much of the screen's width at the least.
let zoomedWidth: CGFloat = 0.5
/// The setup screen's own card, which is silent and replays.
let setupCardSeconds = 9
/// A card with a short line still stays up this long.
let minimumCardSeconds = 4
/// Past this, a line is too much to take in from a small window.
let maximumCardSeconds = 23
/// Before the voice starts on a card, and after it stops, before the player pauses.
let leadIn = 0.3
let leadOut = 0.9
let paper = NSColor(srgbRed: 0.955, green: 0.945, blue: 0.91, alpha: 1)
let ink = NSColor(srgbRed: 0.10, green: 0.13, blue: 0.12, alpha: 1)
/// The red of the dot in Sasu's loop.
let accent = NSColor(srgbRed: 0.76, green: 0.20, blue: 0.15, alpha: 1)

/// With `shots`, the screen the step
/// happens on fills the left, zooming in on what to tap `time` seconds into a card
/// lasting `cardSeconds`, and the text moves to the right.
func draw(
    step: Int,
    of guide: Guide,
    showsHint: Bool,
    shots: [LoadedShot] = [],
    time: Double = 0,
    cardSeconds: Double = 1,
    in context: CGContext
) {
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    defer { NSGraphicsContext.restoreGraphicsState() }

    paper.setFill()
    CGRect(origin: .zero, size: size).fill()

    let hasScreen = !shots.isEmpty
    if hasScreen {
        // The step's screens take turns, sharing the card's time.
        let share = cardSeconds / Double(shots.count)
        let index = min(shots.count - 1, Int(time / share))
        drawScreen(shots[index], time: time - Double(index) * share, in: context)
    }
    let column = hasScreen
        ? CGRect(x: screenPanel.maxX + 56, y: 0, width: size.width - screenPanel.maxX - 56 - 60, height: size.height)
        : CGRect(x: 80, y: 0, width: size.width - 160, height: size.height)

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = hasScreen ? .left : .center
    paragraph.lineBreakMode = .byWordWrapping

    let label = NSAttributedString(
        string: guide.stepLabel(step + 1, guide.steps.count),
        attributes: [
            .font: NSFont.systemFont(ofSize: hasScreen ? 48 : 58, weight: .semibold),
            .foregroundColor: accent,
            .paragraphStyle: paragraph,
        ]
    )
    label.draw(in: CGRect(x: column.minX, y: size.height - 190, width: column.width, height: 80))

    // Japanese and Korean steps run longer: the type shrinks until the card holds it.
    // Japanese has no spaces to wrap at, and Korean beside a screenshot can wrap
    // differently when drawn than when measured, losing its last line, so those
    // steps carry their own line breaks.
    let textWidth = column.width
    var fontSize: CGFloat = hasScreen ? 84 : 104
    var text = NSAttributedString()
    var textHeight: CGFloat = 0
    repeat {
        text = NSAttributedString(
            string: guide.steps[step],
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: ink,
                .paragraphStyle: paragraph,
            ]
        )
        textHeight = text.boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        ).height
        // A line that carries its own break must fit without wrapping again.
        let lines = text.string.split(separator: "\n")
        if lines.count > 1 {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let widest = lines.map { NSAttributedString(string: String($0), attributes: [.font: font]).size().width }.max() ?? 0
            if widest > textWidth { textHeight = .greatestFiniteMagnitude }
        }
        fontSize -= 6
    } while textHeight > 370 && fontSize > 44
    // A little above the middle, never up into the step label, and never down onto
    // the hint, whose top is at most 44 + 62 = 106.
    let textY = max(min((size.height - textHeight) / 2 - 10, 515 - textHeight), 140)
    text.draw(
        with: CGRect(x: column.minX, y: textY, width: textWidth, height: textHeight),
        options: [.usesLineFragmentOrigin]
    )

    // The last step has no next one to play.
    guard showsHint, step < guide.steps.count - 1 else { return }
    // One line at 52, smaller only if it wouldn't fit: Japanese beside a screenshot
    // comes out at 46.
    var hintSize: CGFloat = 52
    var hint = NSAttributedString()
    repeat {
        hint = NSAttributedString(
            string: guide.hint,
            attributes: [
                .font: NSFont.systemFont(ofSize: hintSize, weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.55),
                .paragraphStyle: paragraph,
            ]
        )
        hintSize -= 2
    } while hint.size().width > column.width && hintSize > 30
    hint.draw(in: CGRect(x: column.minX, y: 44, width: column.width, height: ceil(hint.size().height) + 4))
}

/// A screenshot in the phone-shaped panel: the whole width of the screen first, then
/// closer in on the target, which a ring then marks.
func drawScreen(_ shot: LoadedShot, time: Double, in context: CGContext) {
    let width = CGFloat(shot.image.width), height = CGFloat(shot.image.height)
    let aspect = screenPanel.width / screenPanel.height
    let target = CGRect(
        x: shot.target.minX * width, y: shot.target.minY * height,
        width: shot.target.width * width, height: shot.target.height * height
    )
    /// The part of the screen the panel shows, `fraction` of its width, centred on the
    /// target as far as the screen's edges allow.
    func crop(widthFraction fraction: CGFloat) -> CGRect {
        var cropWidth = min(width, width * fraction), cropHeight = cropWidth / aspect
        if cropHeight > height { cropHeight = height; cropWidth = height * aspect }
        let x = min(max(target.midX - cropWidth / 2, 0), width - cropWidth)
        let y = min(max(target.midY - cropHeight / 2, 0), height - cropHeight)
        return CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }
    let wide = crop(widthFraction: 1)
    let close = crop(widthFraction: max(zoomedWidth, target.width * 1.8 / width))
    let linear = min(max((time - wideHold) / zoomDuration, 0), 1)
    let progress = linear * linear * (3 - 2 * linear)
    let shown = CGRect(
        x: wide.minX + (close.minX - wide.minX) * progress,
        y: wide.minY + (close.minY - wide.minY) * progress,
        width: wide.width + (close.width - wide.width) * progress,
        height: wide.height + (close.height - wide.height) * progress
    )
    let scale = screenPanel.width / shown.width
    /// From the screenshot's pixels, top left, to the card's points, bottom left.
    func onCard(_ rect: CGRect) -> CGRect {
        CGRect(
            x: screenPanel.minX + (rect.minX - shown.minX) * scale,
            y: screenPanel.maxY - (rect.maxY - shown.minY) * scale,
            width: rect.width * scale, height: rect.height * scale
        )
    }

    let panel = CGPath(roundedRect: screenPanel, cornerWidth: 36, cornerHeight: 36, transform: nil)
    context.saveGState()
    context.addPath(panel)
    context.clip()
    context.interpolationQuality = .high
    context.draw(shot.image, in: onCard(CGRect(x: 0, y: 0, width: width, height: height)))

    let ringAlpha = min(max((time - wideHold - zoomDuration) / ringFade, 0), 1)
    if ringAlpha > 0 {
        let ring = onCard(target).insetBy(dx: -14, dy: -12)
        let path = CGPath(roundedRect: ring, cornerWidth: min(22, ring.height / 2), cornerHeight: min(22, ring.height / 2), transform: nil)
        context.setAlpha(ringAlpha)
        context.addPath(path)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(12)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(accent.cgColor)
        context.setLineWidth(6)
        context.strokePath()
    }
    context.restoreGState()

    context.addPath(panel)
    context.setStrokeColor(ink.withAlphaComponent(0.12).cgColor)
    context.setLineWidth(2)
    context.strokePath()
}

/// `cardSeconds` is how long each card lasts, the setup screen's card first.
func write(_ guide: Guide, cardSeconds: [Int], to url: URL) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height,
        AVVideoCompressionPropertiesKey: [
            // A quality, not a bit rate: a card holding still then costs next to nothing,
            // and the zoom gets what it needs.
            AVVideoQualityKey: 0.45,
            // Few keyframes: they're most of a still card's cost, and the app seeks
            // to each card exactly, decoding from whichever keyframe came before.
            AVVideoMaxKeyFrameIntervalDurationKey: 10,
        ],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: size.width,
        kCVPixelBufferHeightKey as String: size.height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)

    var index: Int64 = 0
    // Card 0 is the setup screen's; cards 1 onward are the floating window's.
    for card in 0...guide.steps.count - guide.stepsInSasu {
        let step = card == 0 ? 0 : card - 1 + guide.stepsInSasu
        let stepShots = try loadShots(step: step, of: guide)
        for frame in 0..<Int(framesPerSecond) * cardSeconds[card] {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
            )!
            draw(
                step: step, of: guide, showsHint: card > 0, shots: stepShots,
                time: Double(frame) / Double(framesPerSecond), cardSeconds: Double(cardSeconds[card]),
                in: context
            )
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: index, timescale: framesPerSecond))
            index += 1
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
}

var longestClip = 0.0

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

let elevenLabsKey = ProcessInfo.processInfo.environment["ELEVENLABS_API_KEY"] ?? ""

/// One spoken line as an MP3, from the cache when this voice has said it before.
func speech(_ text: String, voice: String) async throws -> URL {
    let cache = root.appendingPathComponent("build/setup-guide-narration")
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    // The whole line goes into the name: two lines can end alike and differ only in
    // their step number or voice.
    let key = "\(speechModel)|\(voice)|\(voiceStability)|\(voiceSimilarity)|\(speechSeed)|\(text)"
    let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    let clip = cache.appendingPathComponent(name + ".mp3")
    if FileManager.default.fileExists(atPath: clip.path) { return clip }

    var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)?output_format=mp3_44100_128")!)
    request.httpMethod = "POST"
    request.setValue(elevenLabsKey, forHTTPHeaderField: "xi-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
        "text": text,
        "model_id": speechModel,
        "seed": speechSeed,
        "voice_settings": ["stability": voiceStability, "similarity_boost": voiceSimilarity],
    ] as [String: Any])
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw NSError(domain: "make-setup-guide-video", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "ElevenLabs refused: \(String(decoding: data.prefix(300), as: UTF8.self))",
        ])
    }
    try data.write(to: clip)
    return clip
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [tool] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "make-setup-guide-video", code: Int(process.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "\(tool) failed: \(text.suffix(400))",
        ])
    }
    return text
}

/// How long each card lasts: the setup screen's, then one per spoken line, each just
/// long enough for its line.
func cardSeconds(for clips: [(url: URL, seconds: Double)]) -> [Int] {
    [setupCardSeconds] + clips.map { max(minimumCardSeconds, Int((leadIn + $0.seconds + leadOut).rounded(.up))) }
}

/// Adds each spoken line to the video at the moment its card starts.
func addNarration(_ clips: [(url: URL, seconds: Double)], cardSeconds: [Int], to video: URL) throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }

    var inputs: [String] = []
    var filters: [String] = []
    var start = cardSeconds[0]
    for (index, clip) in clips.enumerated() {
        let card = index + 1
        let delay = start * 1000 + Int(leadIn * 1000)
        inputs += ["-i", clip.url.path]
        filters.append("[\(card):a]aresample=44100,adelay=\(delay):all=1[a\(card)]")
        start += cardSeconds[card]
    }
    let mixed = (1...clips.count).map { "[a\($0)]" }.joined()
    filters.append("\(mixed)amix=inputs=\(clips.count):normalize=0,apad[audio]")
    let output = work.appendingPathComponent("narrated.mp4")
    try run("ffmpeg", ["-y", "-loglevel", "error", "-i", video.path] + inputs + [
        "-filter_complex", filters.joined(separator: ";"),
        "-map", "0:v", "-map", "[audio]",
        "-c:v", "copy", "-tag:v", "hvc1",
        "-c:a", "aac", "-b:a", "32k", "-ac", "1",
        "-shortest", "-movflags", "+faststart", output.path,
    ])
    try FileManager.default.removeItem(at: video)
    try FileManager.default.moveItem(at: output, to: video)
}

/// The spoken line for each card the floating window shows, with how long each takes.
func narrationClips(for guide: Guide) async throws -> [(url: URL, seconds: Double)] {
    guard let voice = voices[guide.language], guide.spoken.count == guide.steps.count else {
        throw NSError(domain: "make-setup-guide-video", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "\(guide.name) \(guide.language) needs a voice and one spoken line per step.",
        ])
    }
    var clips: [(url: URL, seconds: Double)] = []
    for step in guide.stepsInSasu..<guide.steps.count {
        var line = guide.spoken[step]
        if step == guide.stepsInSasu, let playHint = spokenPlayHint[guide.language] { line += " " + playHint }
        // The Shortcut's English name stays English.
        let text = line
            .replacingOccurrences(of: "Image with Sasu", with: "Image with Sassoo")
            .replacingOccurrences(of: "Sasu", with: spokenSasu[guide.language] ?? "Sasu")
        let label = spokenStep[guide.language]?(step + 1) ?? "\(step + 1)"
        // A person's own recording of the line, "Step 2" included, is used as it is.
        let recording = root.appendingPathComponent("SetupGuideNarration/\(guide.language)/\(guide.name)-\(step + 1).m4a")
        let clip = FileManager.default.fileExists(atPath: recording.path)
            ? recording
            : try await speech("\(label). \(text)", voice: voice)
        let seconds = try await AVURLAsset(url: clip).load(.duration).seconds
        longestClip = max(longestClip, seconds)
        guard leadIn + seconds + leadOut <= Double(maximumCardSeconds) else {
            throw NSError(domain: "make-setup-guide-video", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "\(guide.name) \(guide.language) step \(step + 1) takes \(seconds) s to say; shorten it.",
            ])
        }
        clips.append((clip, seconds))
    }
    return clips
}

let folder = root.appendingPathComponent("Sasu/SetupGuide")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
/// GUIDES and LANGUAGES render only those; the others keep their videos and timings.
func only(_ name: String) -> Set<String>? {
    ProcessInfo.processInfo.environment[name].map { Set($0.split(separator: ",").map(String.init)) }
}
let onlyGuides = only("GUIDES"), onlyLanguages = only("LANGUAGES")
let timingsURL = folder.appendingPathComponent("guide-timings.json")
/// Where each card starts in each video, in seconds, then where the video ends.
var timings = (try? JSONDecoder().decode([String: [Int]].self, from: Data(contentsOf: timingsURL))) ?? [:]
for guide in guides where onlyGuides?.contains(guide.name) ?? true && onlyLanguages?.contains(guide.language) ?? true {
    let file = "\(guide.name)-guide-\(guide.language)"
    let url = folder.appendingPathComponent("\(file).mp4")
    // The screens first: a missing target should stop this before it pays for speech.
    for step in guide.steps.indices { _ = try loadShots(step: step, of: guide) }
    let clips = try await narrationClips(for: guide)
    let seconds = cardSeconds(for: clips)
    try await write(guide, cardSeconds: seconds, to: url)
    try addNarration(clips, cardSeconds: seconds, to: url)
    timings[file] = seconds.reduce(into: [0]) { $0.append($0.last! + $1) }
    print("Wrote \(url.path)")
    try JSONSerialization.data(withJSONObject: timings, options: [.prettyPrinted, .sortedKeys]).write(to: timingsURL)
}
print(String(format: "Longest spoken card: %.1f s", longestClip))
