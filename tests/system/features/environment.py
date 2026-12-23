"""behave's hooks. support/scenario.py holds what each scenario sets up and
gives back."""

from support import scenario


def before_scenario(context, _scenario):
    scenario.begin(context)
