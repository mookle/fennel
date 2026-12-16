"""The @pending marker (Conventions, rule 17).

A pending scenario asserts target behaviour that the stack does not yet
meet, so the run expects it to fail. behave has no such state, so this module
adds it:

- judge() decides the result of a pending scenario from the statuses behave
  gave it and its steps.
- watch() wraps the run of each pending scenario of a feature, so that what
  the scenario reports to its feature, and through it to the run's exit
  status, follows judge(). It leaves every other scenario to behave.
- Summary replaces behave's summary. It counts a pending scenario that failed
  as expected as pending, not failed, and names each pending scenario that
  failed as expected or passed, apart from the passing and failing ones.

A pending scenario that fails at a step, by an assertion or by any other
exception, fails as expected, wherever and for whatever reason it fails. One
that passes fails the run. One with an undefined step, a step behave reports
as pending, or a hook or cleanup error fails the run as behave would fail it,
since that is a fault of the suite, not of the stack.

features/environment.py calls install() before the run, and watch() before
each feature.
"""

from collections.abc import Iterable
from dataclasses import dataclass, field
from enum import Enum

from behave.model_type import Status
from behave.reporter.summary import SummaryReporter

TAG = "pending"


class Verdict(Enum):
    # The scenario did not run: a tag or a dry run left it out.
    NOT_RUN = "not run"
    # A step failed or raised. The run does not count it as a failure.
    FAILED_AS_EXPECTED = "failed as expected"
    # Every step passed. It fails the run.
    PASSED = "passed"
    # An undefined step, a pending step, or a hook or cleanup error. It fails
    # the run, as behave would fail it.
    FAULT = "fault"

    def fails_run(self) -> bool:
        return self in (Verdict.PASSED, Verdict.FAULT)


# The step statuses that make a pending scenario's failure a fault of the
# suite, not the failure it expects.
FAULT_STEP_STATUSES = (
    Status.undefined,
    Status.untested_undefined,
    Status.pending,
    Status.untested_pending,
    Status.hook_error,
    Status.cleanup_error,
)


def is_pending(tags: Iterable[str]) -> bool:
    return TAG in tags


def judge(status: Status, step_statuses: Iterable[Status]) -> Verdict:
    """The result of a pending scenario whose status after its run is STATUS,
    and whose steps, its Background's included, have STEP_STATUSES."""
    steps = list(step_statuses)
    if status in (Status.skipped, Status.untested):
        return Verdict.NOT_RUN
    if status in (Status.hook_error, Status.cleanup_error):
        return Verdict.FAULT
    if any(s in FAULT_STEP_STATUSES for s in steps):
        return Verdict.FAULT
    if any(s in (Status.failed, Status.error) for s in steps):
        return Verdict.FAILED_AS_EXPECTED
    if status == Status.passed:
        return Verdict.PASSED
    return Verdict.FAULT


@dataclass
class Ledger:
    """The pending scenarios of the run that failed as expected, and those
    that passed."""

    failed_as_expected: list = field(default_factory=list)
    passed: list = field(default_factory=list)

    def record(self, scenario, verdict: Verdict) -> None:
        if verdict is Verdict.FAILED_AS_EXPECTED:
            self.failed_as_expected.append(scenario)
        elif verdict is Verdict.PASSED:
            self.passed.append(scenario)

    def expected(self, scenario) -> bool:
        return any(s is scenario for s in self.failed_as_expected)

    def report(self, stream) -> None:
        """Writes the pending scenarios that failed as expected, and those that
        passed, to STREAM."""
        if self.failed_as_expected:
            stream.write(
                "\nPending scenarios that failed as expected, and so do not fail the run:\n"
            )
            for scenario in self.failed_as_expected:
                stream.write(f"  {scenario.location}  {scenario.name}\n")
        if self.passed:
            stream.write(
                "\nPending scenarios that passed, and so fail the run. "
                "Remove the @pending tag of each:\n"
            )
            for scenario in self.passed:
                stream.write(f"  {scenario.location}  {scenario.name}\n")


def run_judged(scenario, run, ledger: Ledger):
    """A replacement for SCENARIO's run method RUN. It runs the scenario as
    behave would, and returns whether it fails the run according to
    judge()."""

    def judged(runner) -> bool:
        failed = run(runner)
        verdict = judge(scenario.status, (s.status for s in scenario.all_steps))
        ledger.record(scenario, verdict)
        if verdict is Verdict.NOT_RUN:
            return failed
        if verdict is Verdict.PASSED:
            # The scenario fails the run, so its feature and behave's summary
            # count it as failed.
            scenario.set_status(Status.failed)
        return verdict.fails_run()

    return judged


def install(context) -> None:
    """Called before the run. It keeps a ledger of the pending scenarios on
    CONTEXT, and replaces behave's summary with Summary."""
    context.pending = Ledger()
    reporters = context.config.reporters
    for i, reporter in enumerate(reporters):
        if type(reporter) is SummaryReporter:
            reporters[i] = Summary(context.config, context.pending, reporter.stream)


def watch(context, feature) -> None:
    """Called before each feature. It wraps the run of each pending scenario of
    FEATURE, an outline's examples included, so that judge() decides whether
    it fails the run."""
    for scenario in feature.walk_scenarios():
        if is_pending(scenario.effective_tags):
            scenario.run = run_judged(scenario, scenario.run, context.pending)


class Summary(SummaryReporter):
    """behave's summary, which counts each pending scenario that failed as
    expected, and each feature whose only failures are such scenarios, as
    pending rather than failed. It names the pending scenarios after the
    failing ones."""

    def __init__(self, config, ledger: Ledger, stream):
        super().__init__(config)
        self.stream = stream
        self.ledger = ledger
        self.feature_summary[Status.pending.name] = 0
        self.scenario_summary[Status.pending.name] = 0

    def process_feature(self, feature):
        self.duration += feature.duration
        name = feature.status.name
        if self._only_expected_failures(feature):
            name = Status.pending.name
        self.feature_summary[name] += 1
        self.process_run_items_for(feature)

    def _only_expected_failures(self, feature) -> bool:
        if feature.status not in (Status.failed, Status.error):
            return False
        failed = [s for s in feature.walk_scenarios() if s.status.has_failed()]
        return bool(failed) and all(self.ledger.expected(s) for s in failed)

    def process_scenario(self, scenario):
        if not self.ledger.expected(scenario):
            super().process_scenario(scenario)
            return
        self.scenario_summary[Status.pending.name] += 1
        for step in scenario:
            self.step_summary[step.status.name] += 1

    def end(self):
        # behave's end(), with the ledger's report after the failing
        # scenarios.
        self.testrun_finished()
        problems = self.show_failed_scenarios and (
            self.failed_scenarios or self.errored_scenarios
        )
        if problems:
            self.print_problematic_scenarios()
        self.ledger.report(self.stream)
        if problems or self.ledger.failed_as_expected or self.ledger.passed:
            self.stream.write("\n")
        self.print_summary()
