// MiruShin storage guard, followed by the unmodified worker of drift 2.36.0.
// The library lives in memory and is copied to IndexedDB. If the browser drops
// one write, saving anything later would mix two versions and corrupt the file.
// Stop at the last complete save and tell the page to reload instead.
(() => {
  const channel = new BroadcastChannel('mirushin-library-storage');
  // A shared worker outlives a page reload while another tab is open. End it so
  // that the reloaded pages read the last complete save again.
  channel.onmessage = event => { if (event.data === 'reload') self.close(); };
  const begin = IDBDatabase.prototype.transaction;
  IDBDatabase.prototype.transaction = function (...args) {
    const writes = args[1] === 'readwrite';
    const stop = () => { this.close(); channel.postMessage(this.name); };
    try {
      const transaction = begin.apply(this, args);
      if (writes) transaction.addEventListener('abort', stop);
      return transaction;
    } catch (error) {
      if (writes) stop();
      throw error;
    }
  };
})();
