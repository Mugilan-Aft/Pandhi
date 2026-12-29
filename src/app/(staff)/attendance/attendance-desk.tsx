"use client";

import { Badge } from "@astryxdesign/core/Badge";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Grid } from "@astryxdesign/core/Grid";
import { Icon } from "@astryxdesign/core/Icon";
import { SelectableCard } from "@astryxdesign/core/SelectableCard";
import { Selector } from "@astryxdesign/core/Selector";
import { Slider } from "@astryxdesign/core/Slider";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useState } from "react";

import { SectionCard } from "@/components/staff/section-card";
import {
  clockIn,
  clockOut,
  correctAttendance,
  exportAttendanceMonth,
  loadAttendance,
  saveAttendanceSettings,
} from "@/lib/attendance/actions";
import {
  summarizeAttendanceToday,
  type AttendanceDesk,
  type AttendanceStaffCard,
} from "@/lib/attendance/schema";
import { AppDialog } from "@/components/staff/app-dialog";
import { displayDate } from "@/lib/reports/date-range";
import { saveJson } from "@/lib/files/save-file";

/** "2026-11-24T04:00..." as "24/11/2026 04:00" (the time as stored). */
function displayDateTime(value: string): string {
  return `${displayDate(value.slice(0, 10))} ${value.slice(11, 16)}`;
}

function place(): Promise<{
  latitude: number | null;
  longitude: number | null;
}> {
  if (!navigator.geolocation) {
    return Promise.resolve({ latitude: null, longitude: null });
  }
  return new Promise((resolve) => {
    navigator.geolocation.getCurrentPosition(
      (position) =>
        resolve({
          latitude: position.coords.latitude,
          longitude: position.coords.longitude,
        }),
      () => resolve({ latitude: null, longitude: null }),
      { enableHighAccuracy: true, timeout: 8000 },
    );
  });
}

function statusMeta(person: AttendanceStaffCard): {
  label: string;
  variant: "success" | "neutral" | "warning";
  icon: "check" | "clock";
} {
  if (person.status === "clocked_in") {
    return { label: "Clocked in", variant: "success", icon: "check" };
  }
  if (person.status === "clocked_out") {
    return { label: "Clocked out", variant: "neutral", icon: "clock" };
  }
  return { label: "Not in", variant: "warning", icon: "clock" };
}

function namesOrNone(people: readonly AttendanceStaffCard[]): string {
  return people.length === 0
    ? "None"
    : people.map((person) => person.displayName).join(", ");
}

export function AttendanceBoard({
  initial,
  isManager,
}: {
  initial: AttendanceDesk;
  isManager: boolean;
}) {
  const [desk, setDesk] = useState<AttendanceDesk>(initial);
  const [selectedPerson, setSelectedPerson] =
    useState<AttendanceStaffCard | null>(null);
  const [entryId, setEntryId] = useState<string | null>(null);
  const [clockInAt, setClockInAt] = useState("");
  const [clockOutAt, setClockOutAt] = useState("");
  const [reason, setReason] = useState("");
  const [year, setYear] = useState("2026");
  const [month, setMonth] = useState("11");
  const [networks, setNetworks] = useState(initial.settings?.networks ?? "");
  const [coords, setCoords] = useState<{
    latitude: number;
    longitude: number;
  } | null>(
    initial.settings?.latitude !== null &&
      initial.settings?.latitude !== undefined &&
      initial.settings?.longitude !== null &&
      initial.settings?.longitude !== undefined
      ? {
          latitude: initial.settings.latitude,
          longitude: initial.settings.longitude,
        }
      : null,
  );
  const [radiusMetres, setRadiusMetres] = useState<number>(
    initial.settings?.radiusMetres ?? 100,
  );
  const [message, setMessage] = useState<string | null>(null);
  const [isBusy, setIsBusy] = useState(false);

  const todaySummary = summarizeAttendanceToday(desk.staff);

  async function refreshDesk() {
    const reloaded = await loadAttendance();
    if ("desk" in reloaded) {
      setDesk(reloaded.desk);
    }
  }

  async function punch(kind: "in" | "out", userId: string) {
    setIsBusy(true);
    const where = await place();
    const result =
      kind === "in"
        ? await clockIn({ userId, ...where })
        : await clockOut({ userId, ...where });
    if (!result.error) {
      await refreshDesk();
      setSelectedPerson(null);
    }
    setIsBusy(false);
    setMessage(
      result.error ?? (kind === "in" ? "Clocked in." : "Clocked out."),
    );
  }

  return (
    <VStack gap={4}>
      <Text>
        Click your card on this shared PC and confirm to clock in or out.
        {desk.locationRequired ? " Location is required." : ""}
        {desk.ipRequired ? " This network is checked." : ""}
      </Text>
      {message ? <Text>{message}</Text> : null}

      <SectionCard title="Team clock-in">
        {desk.staff.length === 0 ? (
          <Text>No active team members yet.</Text>
        ) : (
          <Grid columns={{ minWidth: 200, max: 4 }} gap={3}>
            {desk.staff.map((person) => {
              const badge = statusMeta(person);
              return (
                <SelectableCard
                  key={person.userId}
                  label={`${person.displayName}, ${person.role}, ${badge.label}`}
                  isSelected={selectedPerson?.userId === person.userId}
                  onChange={() => {
                    setSelectedPerson(person);
                    setMessage(null);
                  }}
                >
                  <VStack gap={2} hAlign="start" width="100%">
                    <HStack
                      hAlign="between"
                      vAlign="center"
                      width="100%"
                      gap={2}
                    >
                      <Text weight="bold">{person.displayName}</Text>
                      <Badge
                        label={badge.label}
                        variant={badge.variant}
                        icon={<Icon icon={badge.icon} size="sm" aria-hidden />}
                      />
                    </HStack>
                    <HStack gap={2} vAlign="center" wrap="wrap">
                      <Text type="supporting">{person.role}</Text>
                      {person.isLate ? (
                        <Badge
                          label="Late"
                          variant="error"
                          icon={<Icon icon="warning" size="sm" aria-hidden />}
                        />
                      ) : null}
                    </HStack>
                    {person.todayInAt ? (
                      <Text type="supporting">
                        In {person.todayInAt.slice(11, 16)}
                        {person.todayOutAt
                          ? ` · Out ${person.todayOutAt.slice(11, 16)}`
                          : ""}
                      </Text>
                    ) : null}
                  </VStack>
                </SelectableCard>
              );
            })}
          </Grid>
        )}
      </SectionCard>

      {isManager ? (
        <SectionCard
          title={desk.today ? `Today (${displayDate(desk.today)})` : "Today"}
        >
          <Grid columns={{ minWidth: 200, max: 4 }} gap={3}>
            <VStack gap={1}>
              <Badge
                label={`Present (${todaySummary.present.length})`}
                variant="success"
                icon={<Icon icon="check" size="sm" aria-hidden />}
              />
              <Text>{namesOrNone(todaySummary.present)}</Text>
            </VStack>
            <VStack gap={1}>
              <Badge
                label={`Not in (${todaySummary.notIn.length})`}
                variant="warning"
                icon={<Icon icon="clock" size="sm" aria-hidden />}
              />
              <Text>{namesOrNone(todaySummary.notIn)}</Text>
            </VStack>
            <VStack gap={1}>
              <Badge
                label={`Late (${todaySummary.late.length})`}
                variant="error"
                icon={<Icon icon="warning" size="sm" aria-hidden />}
              />
              <Text>{namesOrNone(todaySummary.late)}</Text>
            </VStack>
            <VStack gap={1}>
              <Badge
                label={`Still clocked in (${todaySummary.clockedIn.length})`}
                variant="info"
                icon={<Icon icon="clock" size="sm" aria-hidden />}
              />
              <Text>{namesOrNone(todaySummary.clockedIn)}</Text>
            </VStack>
          </Grid>
        </SectionCard>
      ) : null}

      <Table
        data={desk.entries}
        idKey="id"
        columns={[
          {
            key: "displayName",
            header: "Name",
            renderCell: (row) => row.displayName,
          },
          { key: "role", header: "Role" },
          { key: "method", header: "Method" },
          {
            key: "businessDate",
            header: "Date",
            renderCell: (row) => displayDate(row.businessDate),
          },
          {
            key: "clockInAt",
            header: "In",
            renderCell: (row) => displayDateTime(row.clockInAt),
          },
          {
            key: "clockOutAt",
            header: "Out",
            renderCell: (row) =>
              row.clockOutAt ? displayDateTime(row.clockOutAt) : "Open",
          },
        ]}
      />

      {isManager ? (
        <SectionCard title="Corrections">
          <Selector
            label="Entry"
            hasClear
            options={desk.entries.map((entry) => ({
              value: entry.id,
              label: `${entry.displayName}, ${displayDate(entry.businessDate)} (${entry.clockInAt.slice(11, 16)})`,
            }))}
            value={entryId}
            onChange={setEntryId}
          />
          <TextInput
            label="Clock in"
            value={clockInAt}
            onChange={setClockInAt}
            description="YYYY-MM-DDTHH:MM"
          />
          <TextInput
            label="Clock out"
            value={clockOutAt}
            onChange={setClockOutAt}
            isOptional
            description="YYYY-MM-DDTHH:MM"
          />
          <TextInput label="Reason" value={reason} onChange={setReason} />
          <Button
            label="Save correction"
            variant="primary"
            isDisabled={isBusy || !entryId}
            onClick={() => {
              if (!entryId) {
                return;
              }
              setIsBusy(true);
              void correctAttendance({
                entryId,
                clockIn: clockInAt,
                clockOut: clockOutAt,
                reason,
              }).then(async (result) => {
                if (!result.error) {
                  await refreshDesk();
                }
                setIsBusy(false);
                setMessage(result.error ?? "Correction saved.");
              });
            }}
          />
          <Text weight="bold">Monthly summary</Text>
          <TextInput
            label="Year"
            value={year}
            onChange={setYear}
            inputMode="numeric"
          />
          <TextInput
            label="Month"
            value={month}
            onChange={setMonth}
            inputMode="numeric"
          />
          <Button
            label="Download month"
            variant="secondary"
            isDisabled={isBusy}
            onClick={() => {
              setIsBusy(true);
              void exportAttendanceMonth({ year, month }).then((result) => {
                setIsBusy(false);
                if (result.error || !result.summary) {
                  setMessage(
                    result.error ?? "The monthly summary could not be read.",
                  );
                  return;
                }
                void saveJson(
                  result.summary,
                  `attendance-${year}-${month}.json`,
                ).then((saved) => setMessage(saved.error ?? saved.message));
              });
            }}
          />
          <Text weight="bold">Place check</Text>
          <TextInput
            label="Allowed networks"
            value={networks}
            onChange={setNetworks}
            isOptional
            description="Comma-separated CIDR, blank to allow any network"
          />
          <HStack gap={2} vAlign="center" wrap="wrap">
            <Button
              label="Use this location"
              variant="secondary"
              isDisabled={isBusy}
              onClick={() => {
                setIsBusy(true);
                void place().then((captured) => {
                  setIsBusy(false);
                  if (
                    captured.latitude === null ||
                    captured.longitude === null
                  ) {
                    setMessage("Allow location access in the browser first.");
                    return;
                  }
                  setCoords({
                    latitude: captured.latitude,
                    longitude: captured.longitude,
                  });
                  setMessage("Current location captured.");
                });
              }}
            />
            {coords ? (
              <>
                <Badge
                  label="Location pinned"
                  variant="success"
                  icon={<Icon icon="check" size="sm" aria-hidden />}
                />
                <Button
                  label="Clear location"
                  variant="ghost"
                  size="sm"
                  onClick={() => setCoords(null)}
                />
              </>
            ) : (
              <Badge
                label="No location fence"
                variant="neutral"
                icon={<Icon icon="info" size="sm" aria-hidden />}
              />
            )}
          </HStack>
          <Slider
            label="Radius (metres)"
            min={25}
            max={500}
            step={25}
            value={radiusMetres}
            onChange={(value: number | [number, number]) => {
              if (typeof value === "number") {
                setRadiusMetres(value);
              }
            }}
            formatValue={(value) => `${value} m`}
            valueDisplay="text"
            isDisabled={!coords}
            description={
              coords
                ? `Staff must be within ${radiusMetres} m when clocking in or out.`
                : "Click Use this location to enable the geofence radius."
            }
          />
          <Button
            label="Save place check"
            variant="secondary"
            isDisabled={isBusy}
            onClick={() => {
              setIsBusy(true);
              void saveAttendanceSettings({
                networks,
                latitude: coords ? String(coords.latitude) : "",
                longitude: coords ? String(coords.longitude) : "",
                radiusMetres: coords ? String(radiusMetres) : "",
              }).then(async (result) => {
                if (!result.error) {
                  await refreshDesk();
                }
                setIsBusy(false);
                setMessage(result.error ?? "Place check saved.");
              });
            }}
          />
        </SectionCard>
      ) : null}

      <AppDialog
        isOpen={selectedPerson !== null}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setSelectedPerson(null);
          }
        }}
        width={420}
        title={
          selectedPerson ? (
            <HStack as="span" gap={2} vAlign="center">
              {selectedPerson.displayName}
              <Badge
                label={statusMeta(selectedPerson).label}
                variant={statusMeta(selectedPerson).variant}
                icon={
                  <Icon
                    icon={statusMeta(selectedPerson).icon}
                    size="sm"
                    aria-hidden
                  />
                }
              />
            </HStack>
          ) : (
            "Clock in or out"
          )
        }
        subtitle={selectedPerson?.role}
        footer={
          selectedPerson ? (
            <>
              <Button label="Cancel" onClick={() => setSelectedPerson(null)} />
              <Button
                label={
                  selectedPerson.status === "clocked_in"
                    ? "Clock out"
                    : "Clock in"
                }
                variant="primary"
                isDisabled={isBusy}
                onClick={() =>
                  void punch(
                    selectedPerson.status === "clocked_in" ? "out" : "in",
                    selectedPerson.userId,
                  )
                }
              />
            </>
          ) : null
        }
      >
        {selectedPerson ? (
          <VStack gap={3}>
            {message ? (
              <Banner status="error" title={message} collapsible={false} />
            ) : null}
            <Text>
              {selectedPerson.status === "clocked_in"
                ? `Clock out ${selectedPerson.displayName} now?`
                : `Clock in ${selectedPerson.displayName} now?`}
            </Text>
            <Text type="supporting">
              The time is saved with the name of the person signed in on this
              PC.
            </Text>
          </VStack>
        ) : null}
      </AppDialog>
    </VStack>
  );
}
