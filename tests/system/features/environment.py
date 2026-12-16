"""behave's hooks. support/scenario.py holds what each scenario sets up and
gives back, and support/pending.py the @pending marker."""

from support import pending, scenario


def before_all(context):
    pending.install(context)


def before_feature(context, feature):
    pending.watch(context, feature)


def before_scenario(context, _scenario):
    scenario.begin(context)
