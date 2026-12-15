"""Verify the official application read token without printing the request or response."""
from http.client import HTTPSConnection, HTTPException
import json
from pathlib import Path
import time


def check():
    token = next((s.partition('=')[2].strip() for s in Path('.env').read_text().splitlines()
                  if s.startswith('TMDB_PUBLIC_READ_ACCESS_TOKEN=')), '')
    if not token:
        raise SystemExit('Official TMDB application token was not supplied')
    for attempt in range(3):
        conn = HTTPSConnection('api.themoviedb.org', timeout=12)
        try:
            conn.request('GET', '/3/authentication', headers={'Authorization': 'Bearer ' + token})
            reply = conn.getresponse()
            if reply.status == 200 and json.loads(reply.read(8192)).get('success') is True:
                print('TMDB application read access verified')
                return
            if reply.status in (401, 403):
                raise SystemExit('TMDB rejected application authentication')
        except (OSError, ValueError, HTTPException):
            pass
        finally:
            conn.close()
        time.sleep(2 ** attempt)
    raise SystemExit('Could not verify TMDB application authentication')


if __name__ == '__main__':
    check()
