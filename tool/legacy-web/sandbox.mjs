import variant from '@jitl/quickjs-wasmfile-release-sync';
import {newVariant, newQuickJSWASMModuleFromVariant} from 'quickjs-emscripten-core';
import {run} from './vm.mjs';

// One process per operation. Only bounded JSON and public document requests
// cross the VM boundary. This worker has no pairing key or connection settings.
self.onmessage = async ({data}) => {
  self.onmessage = null;
  try {
    const module = await newQuickJSWASMModuleFromVariant(newVariant(variant, {
      wasmLocation:new URL('quickjs.wasm',import.meta.url).href,
    }));
    const get = (url,method,body) => new Promise((resolve,reject) => {
      self.onmessage = ({data}) => {
        self.onmessage = null;
        if (data.error) reject(new Error('request'));
        else resolve(data);
      };
      self.postMessage({type:'get',url,method,body});
    });
    self.postMessage({type:'done',value:await run(module,data,get)});
  } catch (error) {
    self.postMessage({type:'error',code:['method','limit'].includes(error.message)?error.message:'module'});
  }
};
