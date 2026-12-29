import { Button } from "@astryxdesign/core/Button";

export function PillButton({
  label,
  href,
  onClick,
  variant = "secondary",
}: {
  label: string;
  href?: string;
  onClick?: () => void;
  variant?: "primary" | "secondary";
}) {
  return (
    <Button
      label={label}
      href={href}
      onClick={onClick}
      variant={variant}
      size="md"
    />
  );
}
