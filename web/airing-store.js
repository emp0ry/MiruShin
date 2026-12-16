// Shared by the app and its notification-only service worker. A read/write
// transaction prevents a push and a library refresh from claiming the same slot.
globalThis.airingStore = (update) => new Promise((resolve, reject) => {
  const open = indexedDB.open('mirushin-airing', 1);
  open.onupgradeneeded = () => open.result.createObjectStore('local');
  open.onerror = () => reject(open.error);
  open.onsuccess = () => {
    const db = open.result;
    const tx = db.transaction('local', 'readwrite');
    const store = tx.objectStore('local');
    const read = store.get('schedule');
    let next;
    read.onsuccess = () => {
      next = update(read.result);
      if (next) store.put(next, 'schedule');
      else store.delete('schedule');
    };
    tx.oncomplete = () => resolve(next);
    tx.onabort = () => reject(tx.error);
    db.close();
  };
});
