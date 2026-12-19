// Shared by the app and its notification-only service worker. A read/write
// transaction prevents a push and a library refresh from claiming the same slot.
// Pairing is independent of both the public metadata cache in localStorage
// and the schedule which the notification worker consumes and deletes.
globalThis.airingStore = update => airingRecord('schedule', update);
globalThis.airingConnection = update => airingRecord('connection', update);

function airingRecord(name, update) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open('mirushin-airing', 1);
    open.onupgradeneeded = () => open.result.createObjectStore('local');
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const db = open.result;
      try {
        const tx = db.transaction('local', update ? 'readwrite' : 'readonly');
        const store = tx.objectStore('local');
        const read = store.get(name);
        let next;
        read.onsuccess = () => {
          next = read.result;
          if (!update) return;
          next = update(next);
          if (next) store.put(next, name);
          else store.delete(name);
        };
        tx.oncomplete = () => resolve(next);
        tx.onabort = () => reject(tx.error || new Error('storage'));
      } catch (error) { reject(error); }
      finally { db.close(); }
    };
  });
}
