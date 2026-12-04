{{flutter_js}}
{{flutter_build_config}}

// Keep the engine and fallback discovery on the same origin in offline builds.
_flutter.loader.load({
  serviceWorkerSettings: { serviceWorkerVersion: {{flutter_service_worker_version}} },
  config: {
    canvasKitBaseUrl: 'canvaskit/',
    fontFallbackBaseUrl: 'assets/fonts/',
  },
});
