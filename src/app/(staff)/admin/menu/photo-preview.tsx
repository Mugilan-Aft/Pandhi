"use client";

/** The chosen photo, before it is uploaded. */
export function PhotoPreview({ file }: { file: File }) {
  return (
    // A local file: there is nothing for next/image to optimise.
    // eslint-disable-next-line @next/next/no-img-element
    <img
      alt="The new photo"
      ref={(image) => {
        if (!image) {
          return;
        }
        const url = URL.createObjectURL(file);
        image.src = url;
        return () => URL.revokeObjectURL(url);
      }}
      style={{
        width: 88,
        height: 88,
        objectFit: "cover",
        borderRadius: "var(--radius-md)",
      }}
    />
  );
}
