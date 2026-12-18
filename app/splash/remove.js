function removeSplashFromWeb() {
  document.getElementById('splash')?.remove();
  document.getElementById('splash-branding')?.remove();
}

window.addEventListener('flutter-first-frame', removeSplashFromWeb, { once: true });
