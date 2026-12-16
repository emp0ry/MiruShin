# Local examples

**English** · [Русский](README.ru.md) · [日本語](README.ja.md) · [Documentation](../../README.md)

Run the Python 3 standard library server. Each service can be hosted separately.
For video playback, first generate a short synthetic MP4 with FFmpeg, or supply
your own authorized MP4 and update the example’s release ID and duration.

```sh
ffmpeg -f lavfi -i 'color=c=teal:s=640x360:d=12:r=24' -c:v libx264 -pix_fmt yuv420p -movflags +faststart /tmp/mirushin-mock.mp4
python3 mock_addon.py --video /tmp/mirushin-mock.mp4
```

Authorize local network access in the install dialog, then install one or more
of these manifests.

- Video and source-specific segments at `http://127.0.0.1:8787/video/manifest.json`
- Manga catalog and pages at `http://127.0.0.1:8787/manga/manifest.json`
- Independent timing at `http://127.0.0.1:8787/timing/manifest.json`

The fixture artwork and captions are synthetic. The reference server listens
only on loopback. It omits public deployment infrastructure and account
handling. Its byte serving is for the small fixture file. For production,
serve real assets through your own HTTP server with Range support.

Run `python3 -m unittest test_mock_addon` from this directory. To also test
the schema definitions, install `jsonschema` in your environment and rerun.
The authored protocol schema and reference server are prepared under MIT.

The validator takes an endpoint name and reads a response file or stdin.

```sh
curl -fsS http://127.0.0.1:8787/manga/mirushin/v1/capabilities.json |
  python3 validate_response.py capabilities
```
