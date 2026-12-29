/**
 * The logo of the POS app itself, for the sign-in page and the loading
 * screen. It is not the restaurant's logo (ShopLogo), which is the one on
 * bills and QR cards. Decorative: the words beside it name the page.
 */
export function PosLogo({ size }: { size: 48 | 64 }) {
  return (
    // A fixed small file; next/image would only add a request.
    // eslint-disable-next-line @next/next/no-img-element
    <img
      src="/icons/pos-logo.png"
      alt=""
      width={size}
      height={size}
      className="pos-app-logo"
    />
  );
}
