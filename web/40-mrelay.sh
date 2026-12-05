#!/bin/sh
# Render the nginx configuration (the container does not start if it fails),
# then keep watching certificates and the status files in the background.
set -e
/render.sh
/watch.sh &
