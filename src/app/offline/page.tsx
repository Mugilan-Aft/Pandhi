import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";

import { SectionCard } from "@/components/staff/section-card";

export default function OfflinePage() {
  return (
    <VStack gap={3}>
      <Heading level={1}>Offline</Heading>
      <Banner
        status="warning"
        title="No internet on this computer"
        description="Nothing new can be saved while offline. Open orders already saved remain on the server until the connection returns."
        container="section"
        collapsible={false}
      />
      <SectionCard title="What to do">
        <VStack gap={2} hAlign="start">
          <Text>
            1. Switch this computer to the backup hotspot if the main internet
            connection is down.
          </Text>
          <Text>
            2. Write paper KOTs for new kitchen orders and enter them into the
            POS later once the internet returns.
          </Text>
          <Text>
            3. Any active order you had in the register stays kept on this
            computer in your browser until it is saved.
          </Text>
          <Button label="Back to POS" href="/pos" variant="primary" />
        </VStack>
      </SectionCard>
    </VStack>
  );
}
