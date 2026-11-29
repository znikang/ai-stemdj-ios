import SwiftUI

/// Graphite chrome; colour only means a deck or a stem (same as the Android app).
enum Theme {
    static let bg = Color(red: 0.043, green: 0.051, blue: 0.063)
    static let card = Color(red: 0.102, green: 0.114, blue: 0.133)
    static let raised = Color(red: 0.169, green: 0.188, blue: 0.220)
    static let outline = Color(red: 0.227, green: 0.251, blue: 0.290)
    static let text = Color(red: 0.914, green: 0.922, blue: 0.933)
    static let dim = Color(red: 0.604, green: 0.631, blue: 0.671)
    static let ink = Color(red: 0.059, green: 0.067, blue: 0.082)
    static let cue = Color(red: 0.961, green: 0.647, blue: 0.141)
    static let deck = [Color(red: 0.357, green: 0.549, blue: 1.0), Color(red: 0.298, green: 0.765, blue: 0.541)]
    static let stems = [
        Color(red: 0.90, green: 0.28, blue: 0.30),  // 鼓
        Color(red: 0.24, green: 0.39, blue: 0.87),  // 貝斯
        Color(red: 0.19, green: 0.64, blue: 0.42),  // 其他
        Color(red: 0.96, green: 0.65, blue: 0.14),  // 人聲
        Color(red: 0.56, green: 0.31, blue: 0.78),  // 吉他
        Color(red: 0.07, green: 0.65, blue: 0.58),  // 鋼琴
    ]
}

func fmt(_ s: Double) -> String {
    let t = max(0, Int(s.rounded(.down)))
    return String(format: "%d:%02d", t / 60, t % 60)
}
