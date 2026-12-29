"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Heading, Text } from "@astryxdesign/core/Text";
import { useState, useSyncExternalStore } from "react";
import { createPortal } from "react-dom";

import { SectionCard } from "@/components/staff/section-card";
import { SavedFileNotice } from "@/components/staff/saved-file-notice";
import { dataUrlBytes, saveFile, type SavedFile } from "@/lib/files/save-file";
import { buildZip } from "@/lib/files/zip";
import { qrDownloadName, QR_NOT_PUBLIC } from "@/lib/floor/table-qr";

import "./qr-sheet.css";

export type QrCard = {
  id: string;
  tableName: string;
  /** The room with its type: a card in the wrong room shows wrong prices. */
  room: string;
  qrSrc: string;
};

/** Twelve cards to an A4 page: three across, four down. */
const PER_PAGE = 12;

/** Pages of one room each, so the cards of two rooms never mix. */
function pages(cards: QrCard[]): QrCard[][] {
  const result: QrCard[][] = [];
  for (const card of cards) {
    const page = result.at(-1);
    if (page && page.length < PER_PAGE && page[0]?.room === card.room) {
      page.push(card);
    } else {
      result.push([card]);
    }
  }
  return result;
}

function Card({
  card,
  restaurantName,
  logoSrc,
}: {
  card: QrCard;
  restaurantName: string;
  logoSrc: string | null;
}) {
  return (
    <VStack gap={1} hAlign="center" className="qr-card">
      <HStack gap={1} vAlign="center" hAlign="center">
        {logoSrc ? (
          // eslint-disable-next-line @next/next/no-img-element
          <img className="qr-card-logo" src={logoSrc} alt="" />
        ) : null}
        <Text weight="bold" className="qr-card-restaurant">
          {restaurantName}
        </Text>
      </HStack>
      <Heading level={2} className="qr-card-table">
        {card.tableName}
      </Heading>
      <Text weight="bold" className="qr-card-room">
        {card.room}
      </Text>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img
        className="qr-card-code"
        src={card.qrSrc}
        alt={`QR code for ${card.tableName}`}
      />
      <Text className="qr-card-hint">Scan to view menu & order</Text>
    </VStack>
  );
}

function subscribe() {
  return () => {};
}

/** Every table's QR code on A4 sheets, ready to print and cut. */
export function QrSheet({
  restaurantName,
  logoSrc,
  isPublic,
  cards,
}: {
  restaurantName: string;
  logoSrc: string | null;
  /** False when the codes would only open on this computer. */
  isPublic: boolean;
  cards: QrCard[];
}) {
  const [saved, setSaved] = useState<SavedFile | null>(null);
  const canUse = isPublic && cards.length > 0;

  function downloadAll() {
    const zip = buildZip(
      cards.map((card) => ({
        name: qrDownloadName(restaurantName, card.tableName, card.room),
        bytes: dataUrlBytes(card.qrSrc),
      })),
    );
    void saveFile(
      new Blob([zip], { type: "application/zip" }),
      qrDownloadName(restaurantName, "all-tables").replace(/\.png$/, ".zip"),
    ).then(setSaved);
  }

  // The print copy is portalled to <body>, so it exists only in the browser.
  const isClient = useSyncExternalStore(
    subscribe,
    () => true,
    () => false,
  );
  const sheets = pages(cards);

  const sheet = (
    <>
      {sheets.map((page, index) => (
        <section
          key={index}
          className="qr-sheet-page"
          aria-label={`QR sheet page ${index + 1}, ${page[0]?.room ?? ""}`}
        >
          {page.map((card) => (
            <Card
              key={card.id}
              card={card}
              restaurantName={restaurantName}
              logoSrc={logoSrc}
            />
          ))}
        </section>
      ))}
    </>
  );

  return (
    <VStack gap={4}>
      <SectionCard title="Table QR codes">
        <VStack gap={3}>
          <Text>
            {cards.length === 0
              ? "No active tables. Add tables in Floor & Tables first."
              : `${cards.length} ${cards.length === 1 ? "table" : "tables"} on ${sheets.length} A4 ${sheets.length === 1 ? "page" : "pages"}, up to 12 to a page. Each room starts on a new page. A QR shows the prices of its own room, so put each card in the room printed on it.`}
          </Text>
          {isPublic ? null : (
            <Banner
              status="warning"
              title="These QR codes are not for printing"
              description={QR_NOT_PUBLIC}
              collapsible={false}
            />
          )}
          <SavedFileNotice saved={saved} />
          <HStack gap={2} wrap="wrap">
            <Button
              label="Print QR codes"
              variant="primary"
              isDisabled={!canUse}
              onClick={() => window.print()}
            />
            <Button
              label="Download all QR codes"
              variant="secondary"
              isDisabled={!canUse}
              onClick={downloadAll}
            />
            <Button
              label="Back to Floor & Tables"
              variant="secondary"
              href="/admin/floors"
            />
          </HStack>
        </VStack>
      </SectionCard>
      {cards.length > 0 ? (
        <VStack gap={3} className="qr-sheet-preview" aria-hidden>
          {sheet}
        </VStack>
      ) : null}
      {isClient && cards.length > 0
        ? createPortal(
            <VStack className="qr-print-root">{sheet}</VStack>,
            document.body,
          )
        : null}
    </VStack>
  );
}
