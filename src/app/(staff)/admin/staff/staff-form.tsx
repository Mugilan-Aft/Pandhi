"use client";

import { Button } from "@astryxdesign/core/Button";
import { Drawer, DrawerHeader } from "@astryxdesign/core/Drawer";
import { Layout, LayoutContent, LayoutFooter } from "@astryxdesign/core/Layout";
import { Selector } from "@astryxdesign/core/Selector";
import { HStack, VStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Switch } from "@astryxdesign/core/Switch";
import { Table } from "@astryxdesign/core/Table";
import { Text } from "@astryxdesign/core/Text";
import { TextInput } from "@astryxdesign/core/TextInput";
import { useRouter } from "next/navigation";
import { useState, useTransition } from "react";

import {
  createStaff,
  deleteStaff,
  resetStaffPassword,
  updateStaff,
} from "@/lib/auth/actions";
import type { StaffRole } from "@/lib/auth/nav";
import {
  roleDescription,
  roleLabel,
  rolesToOffer,
  type TeamMember,
} from "@/lib/auth/staff";
import { AppDialog } from "@/components/staff/app-dialog";

export type TeamPersonRow = TeamMember & {
  lastSignInLabel: string;
};

const roleOptions = (current: StaffRole) =>
  rolesToOffer(current).map((value) => ({
    value,
    label: roleLabel[value],
    description: roleDescription[value],
  }));

const sameName = (typed: string, name: string) =>
  typed.trim().toLowerCase() === name.trim().toLowerCase();

export function PeoplePanel({
  people,
  currentUserId,
}: {
  people: TeamPersonRow[];
  currentUserId: string;
}) {
  const router = useRouter();
  const [message, setMessage] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  // Add person drawer
  const [addOpen, setAddOpen] = useState(false);
  const [addName, setAddName] = useState("");
  const [addEmail, setAddEmail] = useState("");
  const [addPassword, setAddPassword] = useState("");
  const [addRole, setAddRole] = useState<StaffRole>("cashier");
  const [addMessage, setAddMessage] = useState<string | null>(null);

  // Edit person drawer
  const [editing, setEditing] = useState<TeamPersonRow | null>(null);
  const [editName, setEditName] = useState("");
  const [editRole, setEditRole] = useState<StaffRole>("cashier");
  const [editActive, setEditActive] = useState(true);
  const [editMessage, setEditMessage] = useState<string | null>(null);

  // Reset password dialog
  const [passwordTarget, setPasswordTarget] = useState<TeamPersonRow | null>(
    null,
  );
  const [newPassword, setNewPassword] = useState("");
  const [passwordMessage, setPasswordMessage] = useState<string | null>(null);

  // Delete dialog
  const [deleteTarget, setDeleteTarget] = useState<TeamPersonRow | null>(null);
  const [typedName, setTypedName] = useState("");
  const [deleteMessage, setDeleteMessage] = useState<string | null>(null);

  const activeOwnerCount = people.filter(
    (person) => person.role === "owner" && person.active,
  ).length;

  function isLastActiveOwner(person: TeamPersonRow) {
    return person.role === "owner" && person.active && activeOwnerCount <= 1;
  }

  function openAdd() {
    setAddName("");
    setAddEmail("");
    setAddPassword("");
    setAddRole("cashier");
    setAddMessage(null);
    setAddOpen(true);
  }

  function openEdit(person: TeamPersonRow) {
    setEditing(person);
    setEditName(person.displayName);
    setEditRole(person.role);
    setEditActive(person.active);
    setEditMessage(null);
  }

  function openResetPassword(person: TeamPersonRow) {
    setPasswordTarget(person);
    setNewPassword("");
    setPasswordMessage(null);
  }

  function openDelete(person: TeamPersonRow) {
    setDeleteTarget(person);
    setTypedName("");
    setDeleteMessage(null);
  }

  function whyNotDelete(person: TeamPersonRow): string | undefined {
    if (isLastActiveOwner(person)) {
      return "Cannot delete the last active owner.";
    }
    return person.userId === currentUserId
      ? "You cannot delete yourself."
      : undefined;
  }

  function handleDelete() {
    if (!deleteTarget || !sameName(typedName, deleteTarget.displayName)) {
      return;
    }
    const name = deleteTarget.displayName;
    setDeleteMessage(null);
    startTransition(async () => {
      const result = await deleteStaff({ staffId: deleteTarget.id });
      if (result.error) {
        setDeleteMessage(result.error);
        return;
      }
      setDeleteTarget(null);
      const done =
        result.outcome === "archived"
          ? `${name} deleted. Their name stays on past records.`
          : `${name} deleted.`;
      setMessage(result.warning ? `${done} ${result.warning}` : done);
      router.refresh();
    });
  }

  function handleCreate() {
    setAddMessage(null);
    startTransition(async () => {
      const result = await createStaff({
        displayName: addName,
        email: addEmail,
        password: addPassword,
        role: addRole,
      });
      if (result.error) {
        setAddMessage(result.error);
        return;
      }
      setAddOpen(false);
      setMessage(`${addName.trim()} added.`);
      router.refresh();
    });
  }

  function handleUpdate() {
    if (!editing) {
      return;
    }
    setEditMessage(null);
    startTransition(async () => {
      const result = await updateStaff({
        staffId: editing.id,
        displayName: editName,
        role: editRole,
        active: editActive,
      });
      if (result.error) {
        setEditMessage(result.error);
        return;
      }
      setEditing(null);
      setMessage(`${editName.trim()} updated.`);
      router.refresh();
    });
  }

  function handleToggleActive(person: TeamPersonRow) {
    const nextActive = !person.active;
    startTransition(async () => {
      const result = await updateStaff({
        staffId: person.id,
        displayName: person.displayName,
        role: person.role,
        active: nextActive,
      });
      if (result.error) {
        setMessage(result.error);
        return;
      }
      setMessage(
        nextActive
          ? `${person.displayName} reactivated.`
          : `${person.displayName} deactivated.`,
      );
      router.refresh();
    });
  }

  function handleResetPassword() {
    if (!passwordTarget) {
      return;
    }
    setPasswordMessage(null);
    startTransition(async () => {
      const result = await resetStaffPassword({
        userId: passwordTarget.userId,
        password: newPassword,
      });
      if (result.error) {
        setPasswordMessage(result.error);
        return;
      }
      const label = passwordTarget.displayName;
      setPasswordTarget(null);
      setMessage(`Password reset for ${label}.`);
    });
  }

  return (
    <VStack gap={3}>
      <HStack gap={2} vAlign="center" hAlign="between" wrap="wrap">
        <Text>Manage staff accounts, roles, and access status.</Text>
        <Button label="Add person" variant="primary" onClick={openAdd} />
      </HStack>

      {message ? <Text>{message}</Text> : null}

      <Table
        data={people}
        idKey="id"
        hasHover
        columns={[
          {
            key: "displayName",
            header: "Name",
            width: { type: "proportional", value: 1, minWidth: 140 },
          },
          {
            key: "email",
            header: "Email",
            width: { type: "proportional", value: 1.4, minWidth: 200 },
          },
          {
            key: "role",
            header: "Role",
            renderCell: (row) => roleLabel[row.role],
          },
          {
            key: "active",
            header: "Status",
            renderCell: (row) => (
              <HStack gap={1} vAlign="center">
                <StatusDot
                  variant={row.active ? "success" : "neutral"}
                  label={row.active ? "Active" : "Inactive"}
                />
                <Text>{row.active ? "Active" : "Inactive"}</Text>
              </HStack>
            ),
          },
          { key: "lastSignInLabel", header: "Last sign-in" },
          {
            key: "id",
            header: "Actions",
            // Five buttons: wrap, but never cut a label off.
            width: { type: "proportional", value: 2, minWidth: 260 },
            renderCell: (row) => {
              const lastOwner = isLastActiveOwner(row);
              return (
                <HStack gap={1} wrap="wrap">
                  <Button
                    label={`Edit ${row.displayName}`}
                    variant="secondary"
                    size="sm"
                    onClick={() => openEdit(row)}
                  >
                    Edit
                  </Button>
                  <Button
                    label={
                      row.active
                        ? `Deactivate ${row.displayName}`
                        : `Reactivate ${row.displayName}`
                    }
                    variant="secondary"
                    size="sm"
                    isDisabled={isPending || lastOwner}
                    tooltip={
                      lastOwner
                        ? "Cannot deactivate the last active owner."
                        : undefined
                    }
                    onClick={() => handleToggleActive(row)}
                  >
                    {row.active ? "Deactivate" : "Reactivate"}
                  </Button>
                  <Button
                    label={`Reset password ${row.displayName}`}
                    variant="secondary"
                    size="sm"
                    isDisabled={isPending}
                    onClick={() => openResetPassword(row)}
                  >
                    Reset password
                  </Button>
                  <Button
                    label={`Delete ${row.displayName}`}
                    variant="destructive"
                    size="sm"
                    isDisabled={isPending || whyNotDelete(row) !== undefined}
                    tooltip={whyNotDelete(row)}
                    onClick={() => openDelete(row)}
                  >
                    Delete
                  </Button>
                </HStack>
              );
            },
          },
        ]}
      />

      <Drawer
        isOpen={addOpen}
        onOpenChange={setAddOpen}
        label="Add person"
        width={480}
        purpose="form"
        padding={6}
      >
        <Layout
          height="fill"
          header={
            <DrawerHeader
              title="Add person"
              onOpenChange={setAddOpen}
              hasDivider
            />
          }
          content={
            <LayoutContent>
              <VStack gap={3}>
                <TextInput
                  label="Name"
                  value={addName}
                  onChange={setAddName}
                  isRequired
                  autoComplete="off"
                />
                <TextInput
                  label="Email"
                  type="email"
                  value={addEmail}
                  onChange={setAddEmail}
                  isRequired
                  autoComplete="off"
                />
                <Selector
                  label="Role"
                  options={roleOptions("cashier")}
                  value={addRole}
                  description={roleDescription[addRole]}
                  onChange={(value) => {
                    if (value) {
                      setAddRole(value as StaffRole);
                    }
                  }}
                />
                <TextInput
                  label="Temp password"
                  type="password"
                  value={addPassword}
                  onChange={setAddPassword}
                  autoComplete="new-password"
                  description="At least 8 characters."
                  isRequired
                />
              </VStack>
            </LayoutContent>
          }
          footer={
            <LayoutFooter hasDivider>
              <HStack gap={2} hAlign="end" vAlign="center" width="100%">
                {addMessage ? <Text>{addMessage}</Text> : null}
                <Button
                  label="Create account"
                  variant="primary"
                  isLoading={isPending}
                  onClick={handleCreate}
                />
              </HStack>
            </LayoutFooter>
          }
        />
      </Drawer>

      <Drawer
        isOpen={editing !== null}
        onOpenChange={(next) => {
          if (!next) {
            setEditing(null);
          }
        }}
        label="Edit person"
        width={480}
        purpose="form"
        padding={6}
      >
        <Layout
          height="fill"
          header={
            <DrawerHeader
              title={editing ? `Edit ${editing.displayName}` : "Edit person"}
              onOpenChange={(next) => {
                if (!next) {
                  setEditing(null);
                }
              }}
              hasDivider
            />
          }
          content={
            <LayoutContent>
              <VStack gap={3}>
                <TextInput
                  label="Name"
                  value={editName}
                  onChange={setEditName}
                  isRequired
                />
                <Selector
                  label="Role"
                  options={roleOptions(editing?.role ?? editRole)}
                  value={editRole}
                  description={roleDescription[editRole]}
                  onChange={(value) => {
                    if (value) {
                      setEditRole(value as StaffRole);
                    }
                  }}
                />
                <Switch
                  label="Active"
                  value={editActive}
                  onChange={setEditActive}
                  isDisabled={editing ? isLastActiveOwner(editing) : false}
                  disabledMessage="Cannot deactivate the last active owner."
                />
              </VStack>
            </LayoutContent>
          }
          footer={
            <LayoutFooter hasDivider>
              <HStack gap={2} hAlign="end" vAlign="center" width="100%">
                {editMessage ? <Text>{editMessage}</Text> : null}
                <Button
                  label="Save changes"
                  variant="primary"
                  isLoading={isPending}
                  onClick={handleUpdate}
                />
              </HStack>
            </LayoutFooter>
          }
        />
      </Drawer>

      <AppDialog
        isOpen={passwordTarget !== null}
        onOpenChange={(next) => {
          if (!next) {
            setPasswordTarget(null);
          }
        }}
        width={420}
        title={
          passwordTarget
            ? `Reset password — ${passwordTarget.displayName}`
            : "Reset password"
        }
        footer={
          <>
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setPasswordTarget(null)}
            />
            <Button
              label="Save password"
              variant="primary"
              isLoading={isPending}
              onClick={handleResetPassword}
            />
          </>
        }
      >
        <VStack gap={3}>
          <TextInput
            label="New temporary password"
            type="password"
            value={newPassword}
            onChange={setNewPassword}
            autoComplete="new-password"
            description="At least 8 characters."
            isRequired
          />
          {passwordMessage ? <Text>{passwordMessage}</Text> : null}
        </VStack>
      </AppDialog>

      <AppDialog
        isOpen={deleteTarget !== null}
        onOpenChange={(next) => {
          if (!next) {
            setDeleteTarget(null);
          }
        }}
        title={
          deleteTarget ? `Delete ${deleteTarget.displayName}?` : "Delete person"
        }
        footer={
          <>
            <Button
              label="Cancel"
              variant="secondary"
              onClick={() => setDeleteTarget(null)}
            />
            <Button
              label="Delete person"
              variant="destructive"
              isLoading={isPending}
              isDisabled={
                !deleteTarget || !sameName(typedName, deleteTarget.displayName)
              }
              onClick={handleDelete}
            />
          </>
        }
      >
        <VStack gap={3}>
          <Text>
            They lose access at once and leave this list. Their email can be
            used for someone else. This cannot be undone.
          </Text>
          <Text>
            If they are on any bill, payment, shift, attendance or audit record,
            they are archived: those records stay and keep their name. If not,
            they are removed completely.
          </Text>
          <Text>For someone who will be back, use Deactivate instead.</Text>
          <TextInput
            label={`Type ${deleteTarget?.displayName ?? "the name"} to confirm`}
            value={typedName}
            onChange={setTypedName}
            autoComplete="off"
            isRequired
          />
          {deleteMessage ? <Text>{deleteMessage}</Text> : null}
        </VStack>
      </AppDialog>
    </VStack>
  );
}
