import SwiftUI

/// The one colour and the one mark that the app and its widgets both draw.
///
/// Lives outside `LiftLog/` on purpose: this folder compiles into the widget
/// extension as well, and the rest of `Theme` leans on UIKit things (the
/// keyboard dismisser) that don't exist there. `Theme.accent` is this value.
enum Brand {
    /// Terracotta: warm, calm, and quiet beside the ivory and charcoal grounds.
    /// Deep enough that white text on it reads 4.3:1.
    static let accent = Color(red: 0.776, green: 0.380, blue: 0.247)   // #C6613F

    /// Anything drawn *on* the accent.
    static let onAccent = Color.white

    /// The warm grounds the app sits on, here so the home widget matches:
    /// ivory by day, charcoal by night, each with its hairline.
    static let ivory = Color(red: 0.980, green: 0.976, blue: 0.961)      // #FAF9F5
    static let charcoal = Color(red: 0.149, green: 0.149, blue: 0.141)   // #262624
    static let ivoryRule = Color(red: 0.890, green: 0.882, blue: 0.855)  // #E3E1DA
    static let charcoalRule = Color(red: 0.267, green: 0.263, blue: 0.251) // #444340

    /// The old steel cyan, kept for the home widget's "steel" look only.
    static let steel = Color(red: 0.122, green: 0.471, blue: 0.600)   // #1F7899

    /// A stored kebab-case name as a label, casing kept: "over-head-press"
    /// reads "over head press". Here so the widget says it the same way.
    static func readableName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: " ")
    }
}

/// The UserDefaults keys the app and its extensions share. One spelling each:
/// a typo in a string literal would have quietly given the lock screen a
/// default rest for ever.
nonisolated enum Prefs {
    static let muscleMap = "muscle_map"
    /// Dark mode on true black, for OLED, rather than the warm charcoal.
    static let trueBlack = "true_black"
    static let barWeight = "bar_weight"
    static let plateInventory = "plate_inventory"
    static let barOverrides = "bar_overrides"
    static let restTarget = "rest_target"
    static let stravaEnabled = "strava_enabled"
    static let healthEnabled = "health_enabled"
    /// A fresh install chose where the log lives and has not been through
    /// the setup questions yet.
    static let intakePending = "intake_pending"
    /// The setup answers, kept so Set up again starts from them.
    static let intake = "intake"
    static let coachModel = "coach_model"
    static let coachShowCost = "coach_show_cost"
    static let coachFableOK = "coach_fable_ok"
    static let trendsExercise = "trends_exercise"
    static let trendsMode = "trends_mode"
    /// Lifts hidden from the pickers until they're logged again.
    static let liftShelf = "lift_shelf"
}

/// The app's mark: a barbell, drawn rather than shipped as an image so it takes
/// the accent colour, stays crisp at any size, and needs no asset per scale.
///
/// Sized by `height`; the width follows at 2.3:1. Two plates a side, with the bar
/// showing between them and at the sleeves.
struct Barbell: View {
    var height: CGFloat = 24
    var color: Color = Brand.accent

    var body: some View {
        ZStack {
            Capsule()
                .frame(height: height * 0.13)
            HStack(spacing: height * 0.09) {
                plate(0.52)
                plate(1.0)
                Spacer(minLength: height * 0.4)
                plate(1.0)
                plate(0.52)
            }
            .padding(.horizontal, height * 0.09)
        }
        .foregroundStyle(color)
        .frame(width: height * 2.3, height: height)
        .accessibilityHidden(true)
    }

    private func plate(_ scale: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height * 0.07, style: .continuous)
            .frame(width: height * 0.15, height: height * scale)
    }
}
