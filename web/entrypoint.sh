#!/bin/sh
# Render the nginx configuration (the container does not start if it fails),
# keep watching certificates and the status files in the background, then run
# nginx in the foreground.
set -e
/render.sh
/watch.sh &
exec nginx -g 'daemon off;'
