"""Lock-declared dev group pins iniconfig and bundles the full dev environment."""

import dateutil.tz
import iniconfig
import six

print(dateutil.tz.UTC, iniconfig.__name__, six.__version__)
