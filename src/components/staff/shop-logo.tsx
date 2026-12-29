import { Avatar } from "@astryxdesign/core/Avatar";

import { logoInitial } from "@/lib/restaurant/logo";

/**
 * The shop logo as a square tile, or the first letter of the restaurant
 * name when no logo is uploaded. Used in the staff header, Settings, the
 * sign-in page and the table QR menu.
 */
export function ShopLogo({
  name,
  logo,
  size,
}: {
  name: string;
  /** The logo's address; "" or null shows the first letter. */
  logo: string | null;
  size: 32 | 48 | 96;
}) {
  return (
    <Avatar
      name={logoInitial(name)}
      src={logo || undefined}
      alt=""
      size={size}
      shape="rounded"
      tooltip={false}
      className="shop-logo"
    />
  );
}
