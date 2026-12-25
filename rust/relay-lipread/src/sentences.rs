//! The sentences of lip calibration: short, everyday, worded like messages to a coding agent,
//! and between them with every shape the mouth makes in English. The test sentences are spread
//! over the list, so that a tired mouth counts equally for both kinds.

pub struct Sentence {
    pub text: &'static str,
    /// Never trained on: it tests the adapter.
    pub test: bool,
}

const fn practice(text: &'static str) -> Sentence {
    Sentence { text, test: false }
}

const fn test(text: &'static str) -> Sentence {
    Sentence { text, test: true }
}

/// In the order to show them.
pub const SENTENCES: [Sentence; 28] = [
    practice("Please open the file I was working on"),
    practice("Move the button a bit further to the left"),
    test("Please make the menu a little smaller"),
    practice("Why does the page load so slowly"),
    practice("Run all the tests before you finish"),
    practice("Show me what changed since this morning"),
    test("What happened to my last message"),
    practice("That fixed it, thank you very much"),
    practice("Make the window wider and the text bigger"),
    practice("Remove the part we no longer use"),
    test("Look through the whole project for this name"),
    practice("Could you explain how this works"),
    practice("Write a short summary of the problem"),
    test("Fix the bug and tell me why it broke"),
    practice("The photo should fill the whole screen"),
    practice("Put the blue box above the yellow one"),
    practice("I think we should try another way"),
    test("I would rather keep it the way it was"),
    practice("Check if my phone is still connected"),
    practice("Wait for me before you push anything"),
    practice("Both of these buttons do the same thing"),
    test("Can you move this above the picture"),
    practice("Save your work and stop for now"),
    practice("When I press enter nothing happens"),
    test("Start over with a much simpler version"),
    practice("Change the first word to something warmer"),
    practice("Where did you put the old version"),
    test("Show both files next to each other"),
];

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;
    use crate::text::{plain, tokens};

    #[test]
    fn twenty_to_train_and_eight_to_test_that_the_model_can_write() {
        assert_eq!(SENTENCES.iter().filter(|s| s.test).count(), 8);
        let texts: HashSet<String> = SENTENCES.iter().map(|s| plain(s.text)).collect();
        assert_eq!(texts.len(), 28);
        assert!(texts.iter().all(|text| tokens(text).is_some()));
    }
}
