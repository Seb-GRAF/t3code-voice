// ImageFiles on the disk of the machine the companion and the agents run on.

import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { extname, resolve } from "node:path";
import type { ImageFiles } from "../../ports/imageFiles.ts";

const CONTENT_TYPES: Record<string, string> = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".heic": "image/heic",
};

export const diskImageFiles: ImageFiles = {
  async read(path, folder) {
    const contentType = CONTENT_TYPES[extname(path).toLowerCase()];
    if (contentType === undefined) return null;
    try {
      const file = resolve(folder, decodeURI(path).replace(/^~(?=\/)/, homedir()));
      return { contentType, bytes: await readFile(file) };
    } catch {
      return null;
    }
  },
};
