import Foundation

/// The fixed eval set, ordered from a one-screen counter up to a small multi-screen app. Don't reorder or
/// reword casually: results are compared across backends and over time.
public enum EvalPrompts {
    public static let all: [String] = [
        "A counter app with a big number in the middle, Plus and Minus buttons, and a Reset button.",
        "A tip calculator: enter a bill amount, pick a tip percentage with a segmented control, and show the tip and the total.",
        "A to-do list where I can add tasks, tap a task to mark it done, and swipe to delete it.",
        "A stopwatch with Start, Stop and Reset buttons, and a Lap button that adds to a list of lap times.",
        "A temperature converter between Celsius, Fahrenheit and Kelvin, with a number field and a picker for the unit.",
        "A flashcard quiz with eight built-in geography questions: show a question, tap to reveal the answer, then Next, and keep score.",
        "A habit tracker with a list of habits, a daily check-off for each one, and a streak count that updates when I check it.",
        "A notes app with a list screen and a separate editor screen, using navigation, with buttons to add and delete notes.",
        "A two-player tic-tac-toe game that shows whose turn it is, detects wins and draws, and has a New Game button.",
        "A small expense tracker with three tabs: Add Expense, a History list grouped by category, and a Summary screen with totals per category.",
    ]
}
