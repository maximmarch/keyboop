import unittest
import run_stage45_eval as bench
import check_pilot_46 as pilot


class CalibrationChecks(unittest.TestCase):
    def test_pilot_rejects_forbidden_calls_or_shows_even_when_other_counts_are_good(self):
        valid = dict(positives=480, negativesForbid=44, extraShowsForbid=0, forbidModelQueries=0, top1Exact=58)
        pilot.check_positions(valid)
        for key in ("extraShowsForbid", "forbidModelQueries", "negativesForbid", "top1Exact"):
            with self.assertRaises(ValueError):
                pilot.check_positions({**valid, key: int(not valid[key])})

    def test_no_silent_success_when_next_word_has_no_probabilities(self):
        records = [dict(task="completion", mean_logprob=-0.4, ranker_score=0.5),
                   dict(task="next_word", mean_logprob=None, ranker_score=None)]
        with self.assertRaisesRegex(ValueError, "next_word"):
            bench.require_scored_tasks(records)

    def test_invalid_numbers_do_not_count_as_measurements(self):
        with self.assertRaises(ValueError):
            bench.require_scored_tasks([dict(task=t, mean_logprob=0.0, ranker_score=float("nan"))
                                        for t in ("completion", "next_word")])

    def test_measurements_cover_both_tasks(self):
        bench.require_scored_tasks([dict(task=t, mean_logprob=-1.0, ranker_score=0.3)
                                    for t in ("completion", "next_word")])


if __name__ == "__main__":
    unittest.main()
