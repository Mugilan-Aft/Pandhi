"use client";

import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { FileInput } from "@astryxdesign/core/FileInput";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { useRouter } from "next/navigation";
import { useEffect, useState, useTransition } from "react";

import { ShopLogo } from "@/components/staff/shop-logo";
import { SectionCard } from "@/components/staff/section-card";
import {
  removeRestaurantLogo,
  uploadRestaurantLogo,
} from "@/lib/restaurant/actions";
import {
  isLogoType,
  LOGO_HINT,
  LOGO_MAX_BYTES,
  logoExtension,
  logoFileError,
  logoSizeError,
  squareCrop,
  type LogoType,
} from "@/lib/restaurant/logo";

/** The cropped logo is stored at most this many pixels square. */
const LOGO_OUTPUT_SIDE = 512;

type Cropped = { blob: Blob; url: string; type: LogoType };

/** Crops the centred square of an image and scales it down to 512px. */
async function cropToSquare(file: File, type: LogoType): Promise<Cropped> {
  const bitmap = await createImageBitmap(file);
  const sizeError = logoSizeError(bitmap);
  if (sizeError) {
    bitmap.close();
    throw new Error(sizeError);
  }
  const crop = squareCrop(bitmap);
  const side = Math.min(crop.side, LOGO_OUTPUT_SIDE);
  const canvas = document.createElement("canvas");
  canvas.width = side;
  canvas.height = side;
  const context = canvas.getContext("2d");
  if (!context) {
    bitmap.close();
    throw new Error("This browser cannot prepare the logo.");
  }
  context.drawImage(
    bitmap,
    crop.x,
    crop.y,
    crop.side,
    crop.side,
    0,
    0,
    side,
    side,
  );
  bitmap.close();
  const blob = await new Promise<Blob | null>((resolve) =>
    canvas.toBlob(resolve, type, 0.92),
  );
  if (!blob) {
    throw new Error("The logo could not be prepared. Try another image.");
  }
  return { blob, url: URL.createObjectURL(blob), type };
}

/**
 * Settings > Restaurant profile: the shop logo. Pick an image, check the
 * square crop, then save. The header updates without a page reload.
 */
export function ShopLogoCard({
  restaurantName,
  logoUrl: initialLogoUrl,
}: {
  restaurantName: string;
  logoUrl: string | null;
}) {
  const router = useRouter();
  const [logoUrl, setLogoUrl] = useState(initialLogoUrl);
  const [file, setFile] = useState<File | null>(null);
  const [cropped, setCropped] = useState<Cropped | null>(null);
  const [message, setMessage] = useState<{
    status: "success" | "error";
    text: string;
  } | null>(null);
  const [isBusy, startBusy] = useTransition();

  // Free the preview's object URL when it is replaced or the card unmounts.
  useEffect(() => {
    return () => {
      if (cropped) {
        URL.revokeObjectURL(cropped.url);
      }
    };
  }, [cropped]);

  async function choose(next: File | File[] | null) {
    const picked = next instanceof File ? next : null;
    setFile(picked);
    setCropped(null);
    setMessage(null);
    if (!picked) {
      return;
    }
    const error = logoFileError(picked);
    if (error || !isLogoType(picked.type)) {
      setMessage({
        status: "error",
        text: error ?? "Use a PNG, JPG or WebP image.",
      });
      setFile(null);
      return;
    }
    try {
      setCropped(await cropToSquare(picked, picked.type));
    } catch (problem) {
      setMessage({
        status: "error",
        text:
          problem instanceof Error
            ? problem.message
            : "That image could not be read.",
      });
      setFile(null);
    }
  }

  function cancel() {
    setFile(null);
    setCropped(null);
    setMessage(null);
  }

  function save() {
    if (!cropped) {
      return;
    }
    startBusy(async () => {
      const body = new FormData();
      body.append(
        "logo",
        new File([cropped.blob], `logo.${logoExtension(cropped.type)}`, {
          type: cropped.type,
        }),
      );
      const saved = await uploadRestaurantLogo(body);
      if (saved.error) {
        setMessage({ status: "error", text: saved.error });
        return;
      }
      setLogoUrl(saved.logoUrl);
      setFile(null);
      setCropped(null);
      setMessage({ status: "success", text: "Logo saved." });
      router.refresh();
    });
  }

  function remove() {
    startBusy(async () => {
      const removed = await removeRestaurantLogo();
      if (removed.error) {
        setMessage({ status: "error", text: removed.error });
        return;
      }
      setLogoUrl(null);
      setMessage({
        status: "success",
        text: "Logo removed. The first letter of the name shows instead.",
      });
      router.refresh();
    });
  }

  return (
    <SectionCard title="Shop logo">
      <HStack gap={4} vAlign="start" wrap="wrap" className="shop-logo-card">
        <VStack gap={1} hAlign="center">
          <ShopLogo
            name={restaurantName}
            logo={cropped?.url ?? logoUrl ?? ""}
            size={96}
          />
          <Text type="supporting">
            {cropped ? "Preview" : logoUrl ? "Current logo" : "No logo yet"}
          </Text>
        </VStack>
        <VStack gap={2} className="shop-logo-actions">
          {cropped ? (
            <>
              <Text>
                This square is what the header, the bill and the table menu will
                show.
              </Text>
              <HStack gap={2} wrap="wrap">
                <Button
                  label="Save logo"
                  variant="primary"
                  isLoading={isBusy}
                  onClick={save}
                />
                <Button
                  label="Cancel"
                  variant="secondary"
                  isDisabled={isBusy}
                  onClick={cancel}
                />
              </HStack>
            </>
          ) : (
            <>
              <FileInput
                label="Upload logo"
                value={file}
                onChange={(next) => void choose(next)}
                accept="image/png,image/jpeg,image/webp"
                maxSize={LOGO_MAX_BYTES}
                description={LOGO_HINT}
              />
              {logoUrl ? (
                <HStack gap={2}>
                  <Button
                    label="Remove"
                    variant="secondary"
                    isLoading={isBusy}
                    onClick={remove}
                  />
                </HStack>
              ) : null}
            </>
          )}
          {message ? (
            <Banner
              status={message.status}
              title={message.text}
              collapsible={false}
            />
          ) : null}
        </VStack>
      </HStack>
    </SectionCard>
  );
}
