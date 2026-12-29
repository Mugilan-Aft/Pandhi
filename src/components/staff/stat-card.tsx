import type { ReactNode } from "react";
import { Card } from "@astryxdesign/core/Card";
import { Heading } from "@astryxdesign/core/Heading";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";

export function StatCard({
  label,
  value,
  hint,
  suffix,
  detail,
  action,
}: {
  label: string;
  value: string;
  hint?: string;
  suffix?: string;
  detail?: string;
  action?: ReactNode;
}) {
  return (
    <Card padding={3} className="dash-stat-card">
      <VStack gap={2} width="100%">
        <HStack hAlign="between" vAlign="center" width="100%">
          <Text weight="bold">{label}</Text>
          {action}
        </HStack>
        <HStack gap={2} vAlign="end">
          <Heading level={2}>{value}</Heading>
          {suffix ? <Text type="supporting">{suffix}</Text> : null}
          {hint ? (
            <Text weight="bold" color="accent">
              {hint}
            </Text>
          ) : null}
        </HStack>
        {detail ? <Text type="supporting">{detail}</Text> : null}
      </VStack>
    </Card>
  );
}
