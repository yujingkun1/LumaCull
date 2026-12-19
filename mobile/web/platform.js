// Deliver locally produced files through the system picker, or use a browser download.
// Native requests are serialized, so only one bounded slice is in transit at once.
(() => {
  "use strict";
  const ios = window.webkit?.messageHandlers?.luma;
  const android = window.LumaFiles;
  window.lumaNative = ios ? "ios" : android ? "android" : "";
  const promises = new Map();
  let ticket = 0;
  const cleaned = name => {
    const safe = String(name).split(/[\\/]/).pop().replace(/[\x00-\x1f:*?"<>|]+/g, "_").replace(/^[. ]+/, "");
    if (!/\.(jpe?g|json|zip|txt|csv)$/i.test(safe)) throw new Error("不支持这个文件类型");
    return safe.length > 120 ? "LumaCull" + safe.slice(safe.lastIndexOf(".")) : safe;
  };
  window.lumaReply = (id, result, error) => {
    const request = promises.get(id);
    if (!request) return;
    promises.delete(id);
    if (error) request.reject(new Error(error));
    else request.resolve(result);
  };
  async function send(op, body = "") {
    if (ios) return ios.postMessage({op, body});
    const key = ++ticket;
    return new Promise((resolve, reject) => {
      promises.set(key, {resolve, reject});
      try { android.send(key, op, body); }
      catch (e) { promises.delete(key); reject(e); }
    });
  }
  const base64 = blob => new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result.split(",")[1]);
    reader.onerror = () => reject(new Error("读取导出文件失败"));
    reader.readAsDataURL(blob);
  });
  let exporting = false;
  window.lumaSave = async (blob, name) => {
    const fileName = cleaned(name);
    if (!blob?.size) throw new Error("文件为空，请重试");
    if (!window.lumaNative) {
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = fileName;
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 90000);
      return true;
    }
    if (exporting) throw new Error("请先完成上一次导出");
    exporting = true;
    try {
      if (!await send("begin", fileName)) return false;
      const step = 256 * 1024;
      for (let i = 0; i < blob.size; i += step) {
        await send("chunk", await base64(blob.slice(i, i + step)));
      }
      return !!(await send("finish"));
    } catch (e) {
      try { await send("abort"); } catch {}
      throw new Error(e?.message || "保存失败，请检查空间和文件权限");
    } finally { exporting = false; }
  };
  if (!window.lumaNative && window.isSecureContext && location.protocol !== "file:" && "serviceWorker" in navigator) {
    navigator.serviceWorker.register("./sw.js").catch(() => {});
  }
})();
