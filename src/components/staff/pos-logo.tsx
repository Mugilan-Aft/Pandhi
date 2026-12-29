/**
 * The logo of the Pandhi POS platform, for the sign-in page and loading screen.
 * Preserves the wordmark's 1600:831 aspect ratio with object-fit: contain.
 */
export function PosLogo({ size }: { size: 48 | 64 }) {
  const width = Math.round(size * (1600 / 831));
  return (
    // A fixed static asset; next/image would only add an extra request.
    // eslint-disable-next-line @next/next/no-img-element
    <img
      src="/icons/pos-logo.png"
      alt="Pandhi"
      width={width}
      height={size}
      style={{ objectFit: "contain", height: size, width: "auto" }}
      className="pos-app-logo"
    />
  );
}
