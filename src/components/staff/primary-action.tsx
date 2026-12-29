import { Button } from "@astryxdesign/core/Button";
import { Icon } from "@astryxdesign/core/Icon";

export function PrimaryAction({
  label,
  onClick,
  href,
  isDisabled,
  className,
}: {
  label: string;
  onClick?: () => void;
  href?: string;
  isDisabled?: boolean;
  className?: string;
}) {
  return (
    <Button
      label={label}
      onClick={onClick}
      href={href}
      isDisabled={isDisabled}
      className={className}
      variant="primary"
      size="lg"
      width="100%"
      icon={<Icon icon="chevronRight" size="sm" />}
      endContent={<Icon icon="chevronsRight" size="sm" />}
    />
  );
}
