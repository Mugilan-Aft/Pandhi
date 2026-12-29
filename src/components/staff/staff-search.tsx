"use client";

import { Button } from "@astryxdesign/core/Button";
import { VStack } from "@astryxdesign/core/Stack";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";

import { usePosMenu } from "@/components/staff/pos-menu";

export function StaffSearch({
  destinations,
  pagesOnly = false,
  placeholder = "Search (Ctrl+K)",
}: {
  destinations: readonly { href: string; label: string }[];
  pagesOnly?: boolean;
  placeholder?: string;
}) {
  const router = useRouter();
  const menu = usePosMenu();
  const menuMode = !pagesOnly && menu?.claimed === true;
  const [pageQuery, setPageQuery] = useState("");
  const query = menuMode && menu ? menu.query : pageQuery;
  const setQuery = menuMode && menu ? menu.setQuery : setPageQuery;
  const matches = destinations.filter((destination) =>
    destination.label.toLowerCase().includes(query.trim().toLowerCase()),
  );

  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        document
          .querySelector<HTMLInputElement>('input[type="search"]')
          ?.focus();
      }
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  function openFirst() {
    const match = matches[0];
    if (query.trim().length > 0 && match) {
      router.push(match.href);
    }
  }

  return (
    <VStack gap={2} width="100%" className="staff-search-grow">
      <TextInput
        autoComplete="off"
        ref={menuMode ? menu?.inputRef : undefined}
        label="Search"
        type="search"
        value={query}
        onChange={setQuery}
        onEnter={menuMode ? undefined : openFirst}
        placeholder={placeholder}
        startIcon="search"
        width="100%"
        isLabelHidden
      />
      {!menuMode && query.trim().length > 0 ? (
        matches.length === 0 ? (
          <Text>No matching pages.</Text>
        ) : (
          <VStack gap={1}>
            {matches.map((destination) => (
              <Button
                key={destination.href}
                label={destination.label}
                href={destination.href}
                variant="secondary"
              />
            ))}
          </VStack>
        )
      ) : null}
    </VStack>
  );
}
