// The caller supplies validated bytes only. No URLs or credentials.
self.onmessage = async ({data: [bytes, top, height, width]}) => {
  let image;
  try {
    if (width * height > 16777216) throw Error();
    image = await createImageBitmap(new Blob([bytes]), 0, top, width, height);
    const canvas = new OffscreenCanvas(width, height);
    canvas.getContext('2d').drawImage(image, 0, 0);
    image.close();
    const blob = await canvas.convertToBlob({type:'image/png'});
    const result = new Uint8Array(await blob.arrayBuffer());
    self.postMessage(result,[result.buffer]);
  } catch (_) {
    self.postMessage(null);
  } finally {
    image?.close();
  }
};
