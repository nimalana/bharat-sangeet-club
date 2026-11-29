import assert from "node:assert/strict";
import test from "node:test";
import {
  SECTIONS,
  SECTION_LABELS,
  canViewSection,
  menuGroups,
  menuPages,
  resolveSection,
  sectionFromSearch,
  sectionUrl,
} from "../lib/sections.ts";

const ROLES = ["member", "executive", "admin"];

// The finance screen was removed (finance and reimbursements are not run in the
// portal). An old bookmark to it lands on the overview, and it is nowhere to be opened.
test("the removed finance screen is not a section and its old links land on the overview", () => {
  assert.ok(!SECTIONS.includes("finances"));
  assert.equal(sectionFromSearch("?page=finances"), "home");
  assert.equal(sectionFromSearch("?page=finance"), "home");
  assert.equal(sectionFromSearch("?tab=x&page=finances&folder=3"), "home");
  for (const role of ROLES) assert.ok(!menuPages(role).includes("finances"), role);
});

test("?page= opens the screen it names, among other parameters", () => {
  assert.equal(sectionFromSearch("?page=attendance"), "attendance");
  assert.equal(sectionFromSearch("?tab=x&page=documents&folder=3"), "documents");
});

test("every screen the shell can show has an address", () => {
  for (const section of SECTIONS) {
    assert.equal(sectionFromSearch(new URL(sectionUrl("/", section), "https://club.example").search), section, section);
  }
});

test("older links and unknown pages still land somewhere sensible", () => {
  assert.equal(sectionFromSearch("?page=meetings"), "attendance");
  assert.equal(sectionFromSearch("?page=gallery"), "documents");
  assert.equal(sectionFromSearch("?page=nonsense"), "home");
  assert.equal(sectionFromSearch("?page=__proto__"), "home");
  assert.equal(sectionFromSearch("?page=constructor"), "home");
  assert.equal(sectionFromSearch("?page="), "home");
  assert.equal(sectionFromSearch(""), "home");
});

test("sectionUrl keeps the overview at the bare path", () => {
  assert.equal(sectionUrl("/", "home"), "/");
  assert.equal(sectionUrl("/", "attendance"), "/?page=attendance");
});

test("the shared screens render for every signed-in role", () => {
  for (const role of ROLES) {
    for (const section of ["home", "groups", "calendar", "members", "attendance", "recordings", "documents"]) {
      assert.deepEqual(resolveSection(section, role), { kind: "render", section }, `${role} / ${section}`);
    }
  }
});

test("a screen is refused when the role is unknown or missing", () => {
  for (const role of [null, undefined, "", "guest", "Admin", "treasurer"]) {
    assert.deepEqual(resolveSection("attendance", role), { kind: "refused", section: "attendance" }, String(role));
  }
});

test("sign-up requests are for executives and admins only", () => {
  assert.equal(resolveSection("signups", "member").kind, "refused");
  assert.equal(resolveSection("signups", "executive").kind, "render");
  assert.equal(resolveSection("signups", "admin").kind, "render");
});

test("only an admin may open the admin screen, and a refused section is never rendered", () => {
  assert.equal(resolveSection("admin", "admin").kind, "render");
  assert.equal(resolveSection("admin", "executive").kind, "refused");
  assert.equal(resolveSection("admin", "member").kind, "refused");
  assert.equal(resolveSection("admin", null).kind, "refused");
});

test("the sign-up queue is for executives and admins: members and unknown roles are refused", () => {
  assert.equal(resolveSection("signups", "executive").kind, "render");
  assert.equal(resolveSection("signups", "admin").kind, "render");
  for (const role of ["member", null, undefined, "", "guest"]) assert.equal(resolveSection("signups", role).kind, "refused", String(role));
  assert.equal(sectionFromSearch("?page=signups"), "signups");
  assert.equal(SECTION_LABELS.signups, "Sign-up requests");
  assert.ok(!menuPages("member").includes("signups"));
});

test("an unknown role can open the overview and nothing else", () => {
  for (const section of SECTIONS) {
    assert.equal(canViewSection(section, null), section === "home", section);
  }
});

test("every role's menu is in the top bar order, and only admins see Admin", () => {
  for (const role of ROLES) {
    const pages = menuPages(role);
    assert.equal(pages.includes("admin"), role === "admin", `${role} menu lists admin only for admins`);
    assert.equal(new Set(pages).size, pages.length, `${role} menu lists no page twice`);
  }
  assert.deepEqual(menuPages("member"), ["home", "calendar", "members", "recordings", "documents", "groups", "attendance"]);
  assert.deepEqual(menuPages("executive").slice(-1), ["signups"]);
  assert.deepEqual(menuPages("admin").slice(-2), ["signups", "admin"]);
});

test("the menu lists exactly the pages a role may open", () => {
  for (const role of ROLES) {
    const listed = new Set(menuPages(role));
    for (const section of SECTIONS) {
      assert.equal(listed.has(section), canViewSection(section, role), `${role} / ${section}`);
    }
  }
});

test("every menu page has a label and a menu group", () => {
  for (const role of ROLES) {
    for (const group of menuGroups(role)) {
      assert.ok(group.title && group.pages.length, `${role} / ${group.title}`);
      for (const page of group.pages) assert.ok(SECTION_LABELS[page], page);
    }
  }
  // Members open neither page of "Manage club", so they do not get the group at all.
  assert.ok(!menuGroups("member").some((group) => group.title === "MANAGE CLUB"));
  const manage = menuGroups("executive").find((group) => group.pages.includes("signups"));
  assert.equal(manage.title, "MANAGE CLUB");
  assert.equal(manage.clubWide, true);
});
