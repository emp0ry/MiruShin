function removeSplashFromWeb() {
  document.getElementById('splash')?.remove();
}

window.addEventListener('flutter-first-frame', removeSplashFromWeb, { once: true });
