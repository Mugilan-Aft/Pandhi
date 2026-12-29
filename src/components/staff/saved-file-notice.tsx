"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { useState } from "react";

import { showInFolder, type SavedFile } from "@/lib/files/save-file";

/** Where a file went, or why it was not saved. On the till, opens the folder. */
export function SavedFileNotice({ saved }: { saved: SavedFile | null }) {
  const [problem, setProblem] = useState<{
    saved: SavedFile;
    text: string | null;
  } | null>(null);
  if (!saved) {
    return null;
  }
  const { savedName } = saved;
  const error = saved.error ?? (problem?.saved === saved ? problem.text : null);
  return (
    <Banner
      status={error ? "error" : "success"}
      title={error ?? saved.message ?? ""}
      collapsible={false}
      endContent={
        savedName ? (
          <Button
            label="Show in folder"
            size="sm"
            variant="secondary"
            onClick={() =>
              void showInFolder(savedName).then((text) =>
                setProblem({ saved, text }),
              )
            }
          />
        ) : undefined
      }
    />
  );
}
