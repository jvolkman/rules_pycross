"""six is a transitive dep that the graphless pylock never names as one, and dev-only iniconfig must stay isolated."""

import importlib.util

import dateutil.tz
import six

assert importlib.util.find_spec("iniconfig") is None, "dev-only package leaked into default repo"
print(dateutil.tz.UTC, six.__version__)
