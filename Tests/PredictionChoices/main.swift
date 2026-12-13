import Foundation

// Charge one key for acceptance, another per cycle, and a request on every
// attempted manual lookup, including a miss. Never accept a partial prefix.
var score = ChoiceScore()
score.add(candidates: ["pare", "press"], expected: "press the button")
precondition(score.shown == 1 && score.correctFirst == 0 && score.correctThree == 1)
precondition(score.potential == 3 && score.wrongFirst == 1)
score.add(candidates: [], expected: "apple")
precondition(score.potential == 3 && score.cases == 2)
score.add(candidates: ["pear"], expected: "pears")
precondition(score.correctThree == 1 && score.potential == 3)
score.add(candidates: ["book"], expected: "")
precondition(score.unwanted == 1 && score.correctThree == 1 && score.manualNet == -1)
try replayChoices()
