"use client";

import { Avatar } from "@astryxdesign/core/Avatar";
import { Banner } from "@astryxdesign/core/Banner";
import { Button } from "@astryxdesign/core/Button";
import { Collapsible } from "@astryxdesign/core/Collapsible";
import { Drawer, DrawerHeader } from "@astryxdesign/core/Drawer";
import { Layout, LayoutContent } from "@astryxdesign/core/Layout";
import { Selector } from "@astryxdesign/core/Selector";
import { EmptyState } from "@astryxdesign/core/EmptyState";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { Switch } from "@astryxdesign/core/Switch";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextArea } from "@astryxdesign/core/TextArea";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useEffect, useState, useTransition } from "react";

import { AppDialog } from "@/components/staff/app-dialog";
import { ChoiceButtons } from "@/components/staff/choice-buttons";
import { DateField } from "@/components/staff/date-field";
import { CardGrid, FormGrid, FormGridFull } from "@/components/staff/form-grid";
import { MoneyInput } from "@/components/staff/money-input";
import { SectionCard } from "@/components/staff/section-card";
import {
  adjustLoyaltyPoints,
  deleteCustomerData,
  deleteMistakenCustomer,
  enrolCustomer,
  exportCustomer,
  loadPointsHistory,
  mergeCustomers,
  saveCustomerProfile,
  saveLoyaltyProgram,
  saveMembershipTier,
} from "@/lib/customers/actions";
import {
  CASHBACK_WARNING_BASIS_POINTS,
  cashbackBasisPoints,
  filterCustomers,
  isSystemCustomer,
  type CustomerCard,
  type CustomerDirectory,
  type PointsEntry,
} from "@/lib/customers/schema";
import { formatPaise, paiseInput } from "@/lib/money/format";
import { rupeesToPaise } from "@/lib/money/rupees";
import { createCustomer } from "@/lib/pos/actions";
import { displayDate } from "@/lib/reports/date-range";
import { saveJson } from "@/lib/files/save-file";

function outcome(result: { error?: string | null; message?: string }) {
  return result.error ?? result.message ?? null;
}

/** Basis points as a percent with up to one decimal: 10000 -> "100%". */
function percentText(basisPoints: number) {
  const value = basisPoints / 100;
  return `${Number.isInteger(value) ? value : value.toFixed(1)}%`;
}

type ProfileDraft = {
  name: string;
  phone: string;
  birthday: string;
  anniversary: string;
  notes: string;
};

const emptyDraft: ProfileDraft = {
  name: "",
  phone: "",
  birthday: "",
  anniversary: "",
  notes: "",
};

function draftOf(person: CustomerCard): ProfileDraft {
  return {
    name: person.name,
    phone: person.phone ?? "",
    birthday: person.birthday ?? "",
    anniversary: person.anniversary ?? "",
    notes: person.notes ?? "",
  };
}

/** Name | Phone, Birthday | Anniversary, Notes across. */
function CustomerFields({
  draft,
  onChange,
}: {
  draft: ProfileDraft;
  onChange: (next: ProfileDraft) => void;
}) {
  return (
    <FormGrid>
      <TextInput
        label="Name"
        value={draft.name}
        onChange={(name) => onChange({ ...draft, name })}
        isRequired
        autoComplete="off"
      />
      <TextInput
        label="Phone"
        type="tel"
        value={draft.phone}
        onChange={(phone) => onChange({ ...draft, phone })}
        isRequired
        autoComplete="off"
      />
      <DateField
        label="Birthday"
        value={draft.birthday}
        onChange={(birthday) => onChange({ ...draft, birthday })}
        isOptional
      />
      <DateField
        label="Anniversary"
        value={draft.anniversary}
        onChange={(anniversary) => onChange({ ...draft, anniversary })}
        isOptional
      />
      <FormGridFull>
        <TextArea
          label="Notes"
          rows={2}
          value={draft.notes}
          onChange={(notes) => onChange({ ...draft, notes })}
          isOptional
        />
      </FormGridFull>
    </FormGrid>
  );
}

export function CustomersDesk({
  directory: initial,
  isOwner,
  businessDate,
}: {
  directory: CustomerDirectory;
  isOwner: boolean;
  /** Today in the restaurant's timezone, YYYY-MM-DD. */
  businessDate: string;
}) {
  const [directory, setDirectory] = useState(initial);
  const [tab, setTab] = useState("customers");
  const [query, setQuery] = useState("");
  const [openId, setOpenId] = useState<string | null>(null);
  const [addOpen, setAddOpen] = useState(false);
  const [addDraft, setAddDraft] = useState<ProfileDraft>(emptyDraft);
  const [addError, setAddError] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  const shown = filterCustomers(directory.customers, query);
  const realCount = directory.customers.filter(
    (person) => !isSystemCustomer(person),
  ).length;
  const opened = directory.customers.find((person) => person.id === openId);

  function replaceCustomer(person: CustomerCard | null) {
    if (!person) {
      return;
    }
    setDirectory((current) => ({
      ...current,
      customers: current.customers.some((item) => item.id === person.id)
        ? current.customers.map((item) =>
            item.id === person.id ? person : item,
          )
        : [...current.customers, person],
    }));
  }

  function removeCustomer(id: string) {
    setDirectory((current) => ({
      ...current,
      customers: current.customers.filter((person) => person.id !== id),
    }));
    setOpenId(null);
  }

  function addCustomer() {
    setAddError(null);
    startTransition(async () => {
      const created = await createCustomer({
        name: addDraft.name,
        phone: addDraft.phone,
      });
      if (created.error || !created.customer) {
        setAddError(created.error ?? "The customer was not added.");
        return;
      }
      let person = created.customer;
      const extras =
        addDraft.birthday !== "" ||
        addDraft.anniversary !== "" ||
        addDraft.notes.trim() !== "";
      if (extras) {
        const saved = await saveCustomerProfile({
          customerId: person.id,
          name: person.name,
          phone: person.phone ?? addDraft.phone,
          birthday: addDraft.birthday,
          anniversary: addDraft.anniversary,
          serviceMessages: person.serviceMessages,
          marketing: person.marketing,
          notes: addDraft.notes,
        });
        if (saved.error) {
          setAddError(saved.error);
        }
        person = saved.customer ?? person;
      }
      replaceCustomer(person);
      setAddOpen(false);
      setAddDraft(emptyDraft);
      setMessage(`${person.name} added.`);
    });
  }

  return (
    <VStack gap={4}>
      <ChoiceButtons
        label="Customer sections"
        appearance="tabs"
        value={tab}
        onChange={setTab}
        options={[
          { value: "customers", label: "Customers" },
          { value: "loyalty", label: "Loyalty" },
          { value: "tiers", label: "Tiers" },
        ]}
      />
      {message ? (
        <Banner
          status="info"
          title={message}
          collapsible={false}
          isDismissable
          onDismiss={() => setMessage(null)}
        />
      ) : null}

      {tab === "customers" ? (
        <VStack gap={3}>
          <HStack gap={3} vAlign="center" wrap="wrap">
            <TextInput
              label="Search customers"
              isLabelHidden
              type="search"
              startIcon="search"
              placeholder="Name or phone"
              value={query}
              onChange={setQuery}
              width="min(100%, 20rem)"
              autoComplete="off"
            />
            <Button
              label="Add customer"
              variant="primary"
              onClick={() => {
                setAddDraft(emptyDraft);
                setAddError(null);
                setAddOpen(true);
              }}
            />
            <Text type="supporting" aria-live="polite">
              {shown.length === realCount
                ? `${realCount} ${realCount === 1 ? "customer" : "customers"}`
                : `${shown.length} of ${realCount} customers`}
            </Text>
          </HStack>
          <Table
            data={shown}
            idKey="id"
            hasHover
            emptyState={
              <EmptyState
                isCompact
                title={
                  query.trim() === ""
                    ? "No customers yet."
                    : "No customer matches that name or phone."
                }
              />
            }
            columns={[
              {
                key: "name",
                header: "Name",
                renderCell: (row) => (
                  <HStack gap={2} vAlign="center">
                    <Avatar name={row.name} alt="" size="sm" tooltip={false} />
                    <Button
                      label={row.name}
                      variant="ghost"
                      size="sm"
                      tooltip={`Open ${row.name}`}
                      onClick={() => setOpenId(row.id)}
                    />
                  </HStack>
                ),
              },
              {
                key: "phone",
                header: "Phone",
                renderCell: (row) => row.phone ?? "Not set",
              },
              {
                key: "tierName",
                header: "Tier",
                renderCell: (row) => row.tierName ?? "None",
              },
              {
                key: "points",
                header: "Points",
                align: "end",
                renderCell: (row) => row.points.toLocaleString("en-IN"),
              },
              {
                key: "visitCount",
                header: "Visits",
                align: "end",
                renderCell: (row) => String(row.visitCount),
              },
              {
                key: "lifetimeSpendPaise",
                header: "Lifetime spend",
                align: "end",
                renderCell: (row) => formatPaise(row.lifetimeSpendPaise),
              },
              {
                key: "lastVisitOn",
                header: "Last visit",
                renderCell: (row) =>
                  row.lastVisitOn ? displayDate(row.lastVisitOn) : "None",
              },
            ]}
          />
        </VStack>
      ) : null}

      {tab === "loyalty" ? (
        <LoyaltyTab
          directory={directory}
          onSaved={(next, text) => {
            if (next) {
              setDirectory(next);
            }
            setMessage(text);
          }}
        />
      ) : null}

      {tab === "tiers" ? (
        <TiersTab
          directory={directory}
          onSaved={(next, text) => {
            if (next) {
              setDirectory(next);
            }
            setMessage(text);
          }}
        />
      ) : null}

      <AppDialog
        isOpen={addOpen}
        onOpenChange={setAddOpen}
        width={560}
        title="Add customer"
        footer={
          <>
            <Button label="Cancel" onClick={() => setAddOpen(false)} />
            <Button
              label="Add customer"
              variant="primary"
              isLoading={isPending}
              isDisabled={
                addDraft.name.trim() === "" || addDraft.phone.trim() === ""
              }
              onClick={addCustomer}
            />
          </>
        }
      >
        <VStack gap={3}>
          {addError ? (
            <Banner status="error" title={addError} collapsible={false} />
          ) : null}
          <CustomerFields draft={addDraft} onChange={setAddDraft} />
        </VStack>
      </AppDialog>

      <Drawer
        isOpen={opened !== undefined}
        onOpenChange={(isOpen) => {
          if (!isOpen) {
            setOpenId(null);
          }
        }}
        label={opened ? opened.name : "Customer"}
        width={560}
        purpose="form"
        padding={6}
      >
        {opened ? (
          <CustomerPanel
            key={opened.id}
            person={opened}
            directory={directory}
            isOwner={isOwner}
            businessDate={businessDate}
            onClose={() => setOpenId(null)}
            onReplace={replaceCustomer}
            onRemove={removeCustomer}
            onMerged={(kept, sourceId) => {
              setDirectory((current) => ({
                ...current,
                customers: current.customers
                  .filter((person) => person.id !== sourceId)
                  .map((person) => (person.id === kept.id ? kept : person)),
              }));
              setOpenId(kept.id);
            }}
            onMessage={setMessage}
          />
        ) : null}
      </Drawer>
    </VStack>
  );
}

/** The right-side drawer: profile (editable) and points history. */
function CustomerPanel({
  person,
  directory,
  isOwner,
  businessDate,
  onClose,
  onReplace,
  onRemove,
  onMerged,
  onMessage,
}: {
  person: CustomerCard;
  directory: CustomerDirectory;
  isOwner: boolean;
  businessDate: string;
  onClose: () => void;
  onReplace: (person: CustomerCard | null) => void;
  onRemove: (id: string) => void;
  onMerged: (kept: CustomerCard, sourceId: string) => void;
  onMessage: (text: string | null) => void;
}) {
  const [view, setView] = useState("profile");
  const [draft, setDraft] = useState(() => draftOf(person));
  const [error, setError] = useState<string | null>(null);
  const [enrolTierId, setEnrolTierId] = useState<string | null>(null);
  const [validFrom, setValidFrom] = useState(businessDate);
  const [validUntil, setValidUntil] = useState("");
  const [adjustPoints, setAdjustPoints] = useState("");
  const [adjustReason, setAdjustReason] = useState("");
  const [mergeInto, setMergeInto] = useState<string | null>(null);
  const [confirmPhone, setConfirmPhone] = useState("");
  const [history, setHistory] = useState<PointsEntry[] | null>(null);
  const [historyVersion, setHistoryVersion] = useState(0);
  const [isPending, startTransition] = useTransition();

  useEffect(() => {
    if (view !== "points") {
      return;
    }
    let live = true;
    void loadPointsHistory(person.id).then((result) => {
      if (!live) {
        return;
      }
      setHistory(result.entries);
      if (result.error) {
        setError(result.error);
      }
    });
    return () => {
      live = false;
    };
  }, [person.id, view, historyVersion]);

  function done(result: { error?: string | null }, text: string) {
    if (result.error) {
      setError(result.error);
      return false;
    }
    setError(null);
    onMessage(text);
    return true;
  }

  return (
    <Layout
      height="fill"
      header={
        <DrawerHeader
          title={person.name}
          subtitle={[
            person.phone ?? "No phone",
            person.tierName,
            `${person.points.toLocaleString("en-IN")} points`,
          ]
            .filter(Boolean)
            .join(" · ")}
          onOpenChange={onClose}
          hasDivider
        />
      }
      content={
        <LayoutContent>
          <VStack gap={4}>
            <ChoiceButtons
              label="Customer details"
              appearance="tabs"
              value={view}
              onChange={setView}
              options={[
                { value: "profile", label: "Profile" },
                { value: "points", label: "Points history" },
              ]}
            />
            {error ? (
              <Banner status="error" title={error} collapsible={false} />
            ) : null}

            {view === "profile" ? (
              <VStack gap={4}>
                <CustomerFields draft={draft} onChange={setDraft} />
                <HStack gap={2}>
                  <Button
                    label="Save profile"
                    variant="primary"
                    isLoading={isPending}
                    onClick={() =>
                      startTransition(async () => {
                        const result = await saveCustomerProfile({
                          customerId: person.id,
                          ...draft,
                          serviceMessages: person.serviceMessages,
                          marketing: person.marketing,
                        });
                        if (done(result, "Profile saved.")) {
                          onReplace(result.customer);
                        }
                      })
                    }
                  />
                </HStack>

                <VStack gap={3}>
                  <Text weight="semibold">Membership</Text>
                  <FormGrid>
                    <Selector
                      label="Tier"
                      hasClear
                      options={directory.tiers
                        .filter((tier) => tier.active)
                        .map((tier) => ({ value: tier.id, label: tier.name }))}
                      value={enrolTierId}
                      onChange={setEnrolTierId}
                    />
                    <DateField
                      label="Valid from"
                      value={validFrom}
                      onChange={setValidFrom}
                      isRequired
                    />
                    <DateField
                      label="Valid until"
                      value={validUntil}
                      onChange={setValidUntil}
                      description="Blank: no end date."
                      isOptional
                    />
                  </FormGrid>
                  <HStack gap={2}>
                    <Button
                      label="Enrol"
                      isDisabled={isPending || !enrolTierId || validFrom === ""}
                      onClick={() => {
                        if (!enrolTierId) {
                          return;
                        }
                        startTransition(async () => {
                          const result = await enrolCustomer({
                            customerId: person.id,
                            tierId: enrolTierId,
                            validFrom,
                            validUntil: validUntil === "" ? null : validUntil,
                          });
                          if (done(result, "Membership saved.")) {
                            onReplace(result.customer);
                          }
                        });
                      }}
                    />
                  </HStack>
                </VStack>

                <Collapsible
                  trigger={<Text weight="medium">Merge or delete</Text>}
                  defaultIsOpen={false}
                >
                  <VStack gap={4}>
                    <FormGrid>
                      <Selector
                        label="Merge into"
                        description="Bills, visits, points and memberships move to that customer."
                        hasClear
                        options={directory.customers
                          .filter(
                            (other) =>
                              other.id !== person.id &&
                              !isSystemCustomer(other),
                          )
                          .map((other) => ({
                            value: other.id,
                            label: `${other.name}, ${other.phone ?? "no phone"}`,
                          }))}
                        value={mergeInto}
                        onChange={setMergeInto}
                      />
                    </FormGrid>
                    <HStack gap={2} wrap="wrap">
                      <Button
                        label="Merge customers"
                        isDisabled={isPending || !mergeInto}
                        onClick={() => {
                          if (!mergeInto) {
                            return;
                          }
                          startTransition(async () => {
                            const result = await mergeCustomers({
                              sourceId: person.id,
                              targetId: mergeInto,
                            });
                            if (result.error || !result.customer) {
                              setError(
                                result.error ??
                                  "Customers could not be merged.",
                              );
                              return;
                            }
                            onMessage(`Merged into ${result.customer.name}.`);
                            onMerged(result.customer, person.id);
                          });
                        }}
                      />
                      <Button
                        label="Delete customer"
                        variant="destructive"
                        tooltip="Only for a customer with no bills or points"
                        isDisabled={isPending}
                        onClick={() =>
                          startTransition(async () => {
                            const result = await deleteMistakenCustomer(
                              person.id,
                            );
                            if (done(result, "Customer deleted.")) {
                              onRemove(person.id);
                            }
                          })
                        }
                      />
                    </HStack>
                    {isOwner ? (
                      <VStack gap={3}>
                        <Text weight="medium">Owner data request</Text>
                        <FormGrid>
                          <TextInput
                            label="Type the phone to delete personal data"
                            value={confirmPhone}
                            onChange={setConfirmPhone}
                            autoComplete="off"
                          />
                        </FormGrid>
                        <HStack gap={2} wrap="wrap">
                          <Button
                            label="Export customer data"
                            isDisabled={isPending}
                            onClick={() =>
                              startTransition(async () => {
                                const result = await exportCustomer(person.id);
                                if (result.error || !result.export) {
                                  setError(
                                    result.error ?? "The export was not ready.",
                                  );
                                  return;
                                }
                                const saved = await saveJson(
                                  result.export,
                                  `customer-${person.phone || "export"}.json`,
                                );
                                onMessage(saved.error ?? saved.message);
                              })
                            }
                          />
                          <Button
                            label="Delete personal data"
                            variant="destructive"
                            isDisabled={isPending || confirmPhone.trim() === ""}
                            onClick={() =>
                              startTransition(async () => {
                                const result = await deleteCustomerData(
                                  person.id,
                                  confirmPhone,
                                );
                                if (done(result, "Personal data deleted.")) {
                                  onRemove(person.id);
                                }
                              })
                            }
                          />
                        </HStack>
                      </VStack>
                    ) : null}
                  </VStack>
                </Collapsible>
              </VStack>
            ) : (
              <VStack gap={4}>
                <FormGrid>
                  <TextInput
                    label="Points"
                    inputMode="numeric"
                    value={adjustPoints}
                    onChange={setAdjustPoints}
                    description="A minus sign removes points."
                    autoComplete="off"
                  />
                  <TextInput
                    label="Reason"
                    value={adjustReason}
                    onChange={setAdjustReason}
                    autoComplete="off"
                  />
                </FormGrid>
                <HStack gap={2}>
                  <Button
                    label="Record adjustment"
                    isDisabled={isPending || adjustReason.trim() === ""}
                    onClick={() => {
                      const points = Number(adjustPoints);
                      if (!Number.isInteger(points) || points === 0) {
                        setError("Enter a points adjustment other than zero.");
                        return;
                      }
                      startTransition(async () => {
                        const result = await adjustLoyaltyPoints({
                          customerId: person.id,
                          points,
                          reason: adjustReason,
                        });
                        if (done(result, "Points adjusted.")) {
                          onReplace(result.customer);
                          setAdjustPoints("");
                          setAdjustReason("");
                          setHistoryVersion((current) => current + 1);
                        }
                      });
                    }}
                  />
                </HStack>
                <Table
                  data={history ?? []}
                  idKey="id"
                  density="compact"
                  emptyState={
                    <EmptyState
                      isCompact
                      title={history === null ? "Loading…" : "No points yet."}
                    />
                  }
                  columns={[
                    {
                      key: "businessDate",
                      header: "Date",
                      width: { type: "pixel", value: 112 },
                      renderCell: (row) => displayDate(row.businessDate),
                    },
                    {
                      key: "kind",
                      header: "Entry",
                      width: { type: "pixel", value: 96 },
                      renderCell: (row) =>
                        ({
                          earn: "Earned",
                          redeem: "Redeemed",
                          expire: "Expired",
                          adjust: "Adjusted",
                        })[row.kind],
                    },
                    {
                      key: "points",
                      header: "Points",
                      width: { type: "pixel", value: 80 },
                      align: "end",
                      renderCell: (row) =>
                        `${row.points > 0 ? "+" : ""}${row.points.toLocaleString("en-IN")}`,
                    },
                    {
                      key: "billNo",
                      header: "Bill or reason",
                      renderCell: (row) => row.billNo ?? row.reason ?? "",
                    },
                  ]}
                />
              </VStack>
            )}
          </VStack>
        </LayoutContent>
      }
    />
  );
}

function LoyaltyTab({
  directory,
  onSaved,
}: {
  directory: CustomerDirectory;
  onSaved: (next: CustomerDirectory | null, text: string | null) => void;
}) {
  const program = directory.program;
  const [earnRupees, setEarnRupees] = useState(
    program ? paiseInput(program.earnSpendPaise) : "1.00",
  );
  const [redeemRupees, setRedeemRupees] = useState(
    program ? paiseInput(program.redeemValuePaise) : "1.00",
  );
  const [expiryDays, setExpiryDays] = useState(
    program?.expiryDays ? String(program.expiryDays) : "",
  );
  const [active, setActive] = useState(program?.active ?? true);
  const [isPending, startTransition] = useTransition();

  const earnPaise = rupeesToPaise(earnRupees);
  const redeemPaise = rupeesToPaise(redeemRupees);
  const cashback =
    earnPaise && redeemPaise && earnPaise > 0 && redeemPaise > 0
      ? cashbackBasisPoints({
          earnSpendPaise: earnPaise,
          redeemValuePaise: redeemPaise,
        })
      : null;

  return (
    <CardGrid>
      <SectionCard title="Earn and redeem">
        <FormGrid>
          <MoneyInput
            label="Spend for one point"
            value={earnRupees}
            onChange={setEarnRupees}
          />
          <MoneyInput
            label="One point is worth"
            value={redeemRupees}
            onChange={setRedeemRupees}
          />
          <TextInput
            label="Points expire after (days)"
            inputMode="numeric"
            value={expiryDays}
            onChange={setExpiryDays}
            description="Blank: points do not expire."
            isOptional
            autoComplete="off"
          />
        </FormGrid>
        <Switch
          label="Loyalty program on"
          value={active}
          onChange={setActive}
        />
        <HStack gap={2}>
          <Button
            label="Save loyalty"
            variant="primary"
            isLoading={isPending}
            onClick={() => {
              const expiry =
                expiryDays.trim() === "" ? null : Number(expiryDays);
              if (
                earnPaise === null ||
                redeemPaise === null ||
                (expiry !== null && !Number.isInteger(expiry))
              ) {
                onSaved(null, "Check the loyalty amounts and expiry.");
                return;
              }
              startTransition(async () => {
                const result = await saveLoyaltyProgram({
                  earnSpendPaise: earnPaise,
                  redeemValuePaise: redeemPaise,
                  expiryDays: expiry,
                  active,
                });
                onSaved(
                  result.directory ?? null,
                  outcome(result) ?? "Loyalty saved.",
                );
              });
            }}
          />
        </HStack>
      </SectionCard>
      <SectionCard title="What guests get back">
        <VStack gap={2}>
          <Text>
            Earn: 1 point for every{" "}
            {earnPaise ? formatPaise(earnPaise) : "(not set)"} spent.
          </Text>
          <Text>
            Redeem: 1 point pays{" "}
            {redeemPaise ? formatPaise(redeemPaise) : "(not set)"}.
          </Text>
          <Text weight="semibold">
            Effective cashback:{" "}
            {cashback === null ? "not set" : percentText(cashback)} of spend
          </Text>
          {cashback !== null && cashback > CASHBACK_WARNING_BASIS_POINTS ? (
            <Banner
              status="warning"
              title={`Guests get ${percentText(cashback)} back, above the usual 20% ceiling.`}
              description="With Rs 1 per point earned and Rs 1 per point redeemed, every rupee spent comes back in full. Raise the spend for one point or lower what a point is worth."
              collapsible={false}
            />
          ) : null}
        </VStack>
      </SectionCard>
    </CardGrid>
  );
}

function TiersTab({
  directory,
  onSaved,
}: {
  directory: CustomerDirectory;
  onSaved: (next: CustomerDirectory | null, text: string | null) => void;
}) {
  const [tierId, setTierId] = useState<string | null>(null);
  const [tierName, setTierName] = useState("");
  const [rank, setRank] = useState("10");
  const [percent, setPercent] = useState("10");
  const [capRupees, setCapRupees] = useState("50.00");
  const [perks, setPerks] = useState("");
  const [spendRupees, setSpendRupees] = useState("");
  const [validityDays, setValidityDays] = useState("");
  const [tierActive, setTierActive] = useState(true);
  const [isPending, startTransition] = useTransition();

  function chooseTier(next: string | null) {
    setTierId(next);
    const tier = directory.tiers.find((item) => item.id === next);
    if (!tier) {
      return;
    }
    setTierName(tier.name);
    setRank(String(tier.rank));
    setPercent(String(tier.percent));
    setCapRupees(tier.capPaise === null ? "" : paiseInput(tier.capPaise));
    setPerks(tier.perks ?? "");
    setSpendRupees(
      tier.minLifetimeSpendPaise === null
        ? ""
        : paiseInput(tier.minLifetimeSpendPaise),
    );
    setValidityDays(
      tier.validityDays === null ? "" : String(tier.validityDays),
    );
    setTierActive(tier.active);
  }

  return (
    <VStack gap={4}>
      <Table
        data={directory.tiers}
        idKey="id"
        columns={[
          { key: "name", header: "Tier" },
          { key: "rank", header: "Rank", align: "end" },
          {
            key: "percent",
            header: "Discount",
            align: "end",
            renderCell: (row) => `${row.percent}%`,
          },
          {
            key: "capPaise",
            header: "Cap",
            align: "end",
            renderCell: (row) =>
              row.capPaise === null ? "None" : formatPaise(row.capPaise),
          },
          {
            key: "perks",
            header: "Perks",
            renderCell: (row) => row.perks ?? "None",
          },
          {
            key: "minLifetimeSpendPaise",
            header: "Joins at spend",
            align: "end",
            renderCell: (row) =>
              row.minLifetimeSpendPaise === null
                ? "Manual"
                : formatPaise(row.minLifetimeSpendPaise),
          },
        ]}
      />
      <CardGrid>
        <SectionCard title={tierId ? "Edit tier" : "New tier"}>
          <FormGrid>
            <Selector
              label="Saved tier"
              description="Pick one to edit; clear it to add a new tier."
              hasClear
              options={directory.tiers.map((tier) => ({
                value: tier.id,
                label: tier.name,
              }))}
              value={tierId}
              onChange={chooseTier}
            />
            <TextInput
              label="Name"
              value={tierName}
              onChange={setTierName}
              autoComplete="off"
            />
            <TextInput
              label="Rank"
              inputMode="numeric"
              value={rank}
              onChange={setRank}
              autoComplete="off"
            />
            <TextInput
              label="Discount %"
              inputMode="numeric"
              value={percent}
              onChange={setPercent}
              autoComplete="off"
            />
            <MoneyInput
              label="Discount cap"
              value={capRupees}
              onChange={setCapRupees}
            />
            <MoneyInput
              label="Joins at lifetime spend"
              value={spendRupees}
              onChange={setSpendRupees}
              description="Blank: enrol by hand only."
              isOptional
            />
            <TextInput
              label="Valid for (days)"
              inputMode="numeric"
              value={validityDays}
              onChange={setValidityDays}
              description="For spend enrolment."
              isOptional
              autoComplete="off"
            />
            <FormGridFull>
              <TextInput
                label="Perks"
                value={perks}
                onChange={setPerks}
                isOptional
                autoComplete="off"
              />
            </FormGridFull>
          </FormGrid>
          <Text type="supporting">
            The discount is a bill rule; the cap limits it, and billing enforces
            both.
          </Text>
          <Switch label="Tier on" value={tierActive} onChange={setTierActive} />
          <HStack gap={2}>
            <Button
              label="Save tier"
              variant="primary"
              isLoading={isPending}
              onClick={() => {
                const capPaise = rupeesToPaise(capRupees || "0");
                const minLifetimeSpendPaise =
                  spendRupees.trim() === "" ? null : rupeesToPaise(spendRupees);
                const parsedRank = Number(rank);
                const parsedPercent = Number(percent);
                const parsedValidity =
                  validityDays.trim() === "" ? null : Number(validityDays);
                if (
                  capPaise === null ||
                  (spendRupees.trim() !== "" &&
                    minLifetimeSpendPaise === null) ||
                  !Number.isInteger(parsedRank) ||
                  !Number.isInteger(parsedPercent) ||
                  (parsedValidity !== null && !Number.isInteger(parsedValidity))
                ) {
                  onSaved(null, "Check the membership tier.");
                  return;
                }
                startTransition(async () => {
                  const result = await saveMembershipTier({
                    tierId,
                    name: tierName,
                    rank: parsedRank,
                    percent: parsedPercent,
                    capPaise,
                    perks,
                    minLifetimeSpendPaise,
                    validityDays: parsedValidity,
                    active: tierActive,
                  });
                  onSaved(
                    result.directory ?? null,
                    outcome(result) ?? "Tier saved.",
                  );
                });
              }}
            />
          </HStack>
        </SectionCard>
      </CardGrid>
    </VStack>
  );
}
