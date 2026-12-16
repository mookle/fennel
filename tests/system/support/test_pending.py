"""Tests of the @pending marker in support/pending.py: the rule that decides a
pending scenario's result, and behave runs that use the suite's own hooks."""

import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
from behave.model_type import Status

from support.pending import Verdict, is_pending, judge

SUITE = Path(__file__).resolve().parent.parent

# The judge.


def test_a_pending_scenario_with_a_failed_step_fails_as_expected():
    verdict = judge(Status.failed, [Status.passed, Status.failed, Status.skipped])
    assert verdict is Verdict.FAILED_AS_EXPECTED
    assert not verdict.fails_run()


def test_a_pending_scenario_whose_step_raises_fails_as_expected():
    verdict = judge(Status.error, [Status.passed, Status.error])
    assert verdict is Verdict.FAILED_AS_EXPECTED
    assert not verdict.fails_run()


def test_a_pending_scenario_that_passes_fails_the_run():
    verdict = judge(Status.passed, [Status.passed, Status.passed])
    assert verdict is Verdict.PASSED
    assert verdict.fails_run()


def test_judge_fails_the_run_for_a_pending_scenario_with_an_undefined_step():
    verdict = judge(Status.error, [Status.passed, Status.undefined])
    assert verdict is Verdict.FAULT
    assert verdict.fails_run()


def test_an_undefined_step_after_the_failed_step_fails_the_run():
    verdict = judge(Status.failed, [Status.failed, Status.undefined])
    assert verdict is Verdict.FAULT
    assert verdict.fails_run()


@pytest.mark.parametrize("step", [Status.pending, Status.hook_error])
def test_a_pending_step_or_a_step_hook_error_fails_the_run(step):
    assert judge(Status.error, [Status.passed, step]).fails_run()


@pytest.mark.parametrize("status", [Status.hook_error, Status.cleanup_error])
def test_a_hook_or_cleanup_error_fails_the_run(status):
    assert judge(status, [Status.failed]).fails_run()


@pytest.mark.parametrize("status", [Status.skipped, Status.untested])
def test_a_scenario_that_did_not_run_has_no_verdict(status):
    assert judge(status, [Status.skipped]) is Verdict.NOT_RUN


def test_only_the_pending_tag_marks_a_scenario_pending():
    assert is_pending({"pending", "017-outcome-1"})
    assert not is_pending({"017-outcome-1", "pending-review"})


# behave runs with the suite's hooks, features/environment.py.

STEPS = """
from behave import step


@step("a step that passes")
def passes(context):
    pass


@step("a step that fails")
def fails(context):
    raise AssertionError("the check fails")


@step("a step that raises")
def raises(context):
    raise KeyError("no such key")
"""


def run_behave(tmp_path: Path, feature: str) -> subprocess.CompletedProcess:
    """Runs behave on FEATURE with the suite's hooks and the steps above, and
    returns the completed run."""
    features = tmp_path / "features"
    (features / "steps").mkdir(parents=True)
    shutil.copy(SUITE / "features" / "environment.py", features / "environment.py")
    (features / "steps" / "steps.py").write_text(STEPS)
    (features / "probe.feature").write_text(feature)
    env = dict(os.environ, PYTHONPATH=str(SUITE))
    return subprocess.run(
        [sys.executable, "-m", "behave", "--no-color", "--no-capture", "features"],
        check=False,
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )


PASSING = """
  Scenario: An ordinary scenario that passes
    Given a step that passes
"""

PENDING_FAILS = """
  @pending
  Scenario: A pending scenario that fails
    Given a step that passes
    Then a step that fails
    And a step that passes
"""

PENDING_RAISES = """
  @pending
  Scenario: A pending scenario that raises
    Then a step that raises
"""

PENDING_PASSES = """
  @pending
  Scenario: A pending scenario that passes
    Given a step that passes
"""

PENDING_UNDEFINED = """
  @pending
  Scenario: A pending scenario with an undefined step
    Given a step that passes
    Then a step that nobody defined
"""

FAILING = """
  Scenario: An ordinary scenario that fails
    Given a step that fails
"""


def feature(*scenarios: str) -> str:
    return "Feature: Probe\n" + "".join(scenarios)


def section(out: str, heading: str) -> str:
    """The lines of OUT under HEADING, up to the next blank line."""
    lines = out.split("\n")
    if heading not in lines:
        raise AssertionError(f"the output has no line {heading!r}: {out}")
    rest = lines[lines.index(heading) + 1 :]
    return "\n".join(rest[: rest.index("")] if "" in rest else rest)


EXPECTED = "Pending scenarios that failed as expected, and so do not fail the run:"
PASSED = (
    "Pending scenarios that passed, and so fail the run. "
    "Remove the @pending tag of each:"
)


def test_pending_scenarios_that_fail_do_not_fail_the_run(tmp_path):
    run = run_behave(tmp_path, feature(PASSING, PENDING_FAILS, PENDING_RAISES))
    assert run.returncode == 0, run.stdout + run.stderr
    listed = section(run.stdout, EXPECTED)
    assert "A pending scenario that fails" in listed
    assert "A pending scenario that raises" in listed
    assert "An ordinary scenario that passes" not in listed
    assert "Failing scenarios:" not in run.stdout
    assert "Errored scenarios:" not in run.stdout
    assert "1 scenario passed, 0 failed, 0 skipped, 2 pending" in run.stdout
    assert "1 feature passed" not in run.stdout


def test_a_pending_scenario_that_passes_fails_the_run_and_is_named(tmp_path):
    run = run_behave(tmp_path, feature(PASSING, PENDING_PASSES))
    assert run.returncode == 1, run.stdout + run.stderr
    assert "A pending scenario that passes" in section(run.stdout, PASSED)
    assert "A pending scenario that passes" in section(run.stdout, "Failing scenarios:")
    assert EXPECTED not in run.stdout


def test_a_run_with_a_pending_scenario_with_an_undefined_step_fails(tmp_path):
    run = run_behave(tmp_path, feature(PASSING, PENDING_UNDEFINED))
    assert run.returncode == 1, run.stdout + run.stderr
    assert "A pending scenario with an undefined step" in section(
        run.stdout, "Errored scenarios:"
    )
    assert EXPECTED not in run.stdout


def test_an_ordinary_scenario_that_fails_still_fails_the_run(tmp_path):
    run = run_behave(tmp_path, feature(PENDING_FAILS, FAILING))
    assert run.returncode == 1, run.stdout + run.stderr
    assert "An ordinary scenario that fails" in section(
        run.stdout, "Failing scenarios:"
    )
    assert "A pending scenario that fails" in section(run.stdout, EXPECTED)
    assert "A pending scenario that fails" not in section(
        run.stdout, "Failing scenarios:"
    )


def test_the_control_a_run_with_only_passing_scenarios_names_no_pending_scenario(
    tmp_path,
):
    run = run_behave(tmp_path, feature(PASSING))
    assert run.returncode == 0, run.stdout + run.stderr
    assert "Pending scenarios" not in run.stdout
