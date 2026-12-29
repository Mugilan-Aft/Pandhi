import { Button } from "@astryxdesign/core/Button";
import type { ReactNode } from "react";

export function IconButton({
  label,
  icon,
  onClick,
}: {
  label: string;
  icon: ReactNode;
  onClick?: () => void;
}) {
  return (
    <Button
      label={label}
      icon={icon}
      isIconOnly
      tooltip={label}
      onClick={onClick}
      variant="secondary"
      size="lg"
    />
  );
}
