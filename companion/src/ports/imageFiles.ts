// The pictures agents leave on the companion's machine, such as the screenshots their
// messages show.

import type { ImageFile } from "./t3Backend.ts";

export interface ImageFiles {
  /**
   * `path` is as the agent wrote it: absolute, from the home folder, or from `folder`. Null
   * when there is no picture there.
   */
  read(path: string, folder: string): Promise<ImageFile | null>;
}
