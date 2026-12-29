import { Card } from "@astryxdesign/core/Card";
import { Skeleton } from "@astryxdesign/core/Skeleton";
import { VStack } from "@astryxdesign/core/Stack";

export function DashboardSkeleton() {
  return (
    <VStack gap={2} width="100%">
      <VStack gap={2} width="100%" className="dash-stats">
        <Skeleton height="6.25rem" index={0} />
        <Skeleton height="6.25rem" index={1} />
        <Skeleton height="6.25rem" index={2} />
        <Skeleton height="6.25rem" index={3} />
        <Skeleton height="6.25rem" index={4} />
      </VStack>
      <VStack gap={2} width="100%" className="dash-mid">
        <Card padding={4}>
          <VStack gap={3}>
            <Skeleton height="1.5rem" width="40%" index={0} />
            <Skeleton height="12rem" index={1} />
          </VStack>
        </Card>
        <Card padding={4}>
          <VStack gap={3}>
            <Skeleton height="1.5rem" width="30%" index={2} />
            <Skeleton height="8rem" radius="rounded" index={3} />
          </VStack>
        </Card>
      </VStack>
      <VStack gap={2} width="100%" className="dash-low">
        <Card padding={4}>
          <Skeleton height="12rem" index={4} />
        </Card>
        <Card padding={4}>
          <Skeleton height="12rem" index={5} />
        </Card>
      </VStack>
    </VStack>
  );
}
