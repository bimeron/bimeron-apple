"""Select a local development commit without changing either default pin."""
import re


def development_revision(pin, requested):
    if requested is None:
        return pin
    if not re.fullmatch('[0-9a-f]{40}', requested):
        raise ValueError('Expected a full lowercase Core commit SHA')
    return requested
