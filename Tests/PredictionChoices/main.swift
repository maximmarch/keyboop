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

// Verify legacy rollback vs weighted policy distinction without altering 0.6.2 replay defaults.
let policyCheckNext = NextWordIndex(one: ["качественные": "дороги"], two: ["за обратную": "связь"])
let policyCheckIndex = WordCompletionIndex(words: ["present", "presentation"], frequencies: ["present": 15, "presentation": 50])
precondition(PredictionDecision.resolve(before: "более качественные ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: policyCheckIndex, next: policyCheckNext,
                                        policy: .legacy) == .dictionary(prefix: "", suffix: "дороги"))
precondition(PredictionDecision.resolve(before: "более качественные ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: policyCheckIndex, next: policyCheckNext,
                                        policy: .weighted(uncertainty: .silent)) == .skip(.noMatch))
precondition(PredictionDecision.resolve(before: "Спасибо за обратную ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: policyCheckIndex, next: policyCheckNext,
                                        policy: .weighted(uncertainty: .silent)) == .dictionary(prefix: "", suffix: "связь"))
try replayChoices()
