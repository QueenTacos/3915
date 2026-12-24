import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { BrowserRouter, Routes, Route, Navigate } from "react-router-dom";
import "./styles.css";
import { AuthProvider } from "./lib/auth";
import { Guard } from "./components/ui";
import { Home, SvsSchedule, Transfer, Login, Register, Account } from "./pages/public/Public";
import StateCalendar from "./pages/StateCalendar";
import { MemberSvs } from "./pages/member/Svs";
import { GroupPage } from "./pages/leader/Group";
import { AdminHome, Overview, Members, StateAlliances, Content, AuditHistory } from "./pages/admin/Admin";
import { Roster, Groups, Capacity, Invitations, Cycles } from "./pages/admin/AdminTransfer";
import TransferManagement from "./pages/admin/TransferManagement";
import { StateAnalytics } from "./pages/admin/StateAnalytics";
import { AdvancedIntelligence } from "./pages/admin/AdvancedIntelligence";
import { AdminSvs } from "./pages/admin/AdminSvs";
import { AllianceDashboard } from "./pages/alliance/Alliance";
import { OwnerPage } from "./pages/owner/Owner";

const admin = (el: React.ReactNode) => <Guard need="admin">{el}</Guard>;

createRoot(document.getElementById("root")!).render(
  <StrictMode>
    <AuthProvider>
      <BrowserRouter>
        <Routes>
          <Route path="/" element={<Home />} />
          <Route path="/svs/schedule" element={<SvsSchedule />} />
          <Route path="/calendar" element={<Guard need="calendar"><StateCalendar /></Guard>} />
          <Route path="/transfer" element={<Transfer />} />
          <Route path="/login" element={<Login />} />
          <Route path="/register" element={<Register />} />
          <Route path="/account" element={<Guard need="signedIn"><Account /></Guard>} />
          <Route path="/svs" element={<Guard need="member"><MemberSvs /></Guard>} />
          <Route path="/group" element={<Guard need="leader"><GroupPage /></Guard>} />
          <Route path="/alliance" element={<Guard need="member"><AllianceDashboard /></Guard>} />
          <Route path="/admin" element={admin(<AdminHome />)} />
          <Route path="/admin/advanced-intelligence" element={admin(<AdvancedIntelligence />)} />
          <Route path="/admin/state-analytics" element={<Guard need="analytics"><StateAnalytics /></Guard>} />
          <Route path="/admin/transfer" element={admin(<Overview />)} />
          <Route path="/admin/transfer/management" element={admin(<TransferManagement />)} />
          <Route path="/admin/state-settings" element={admin(<AdminSvs section="settings" />)} />
          <Route path="/admin/svs/bags" element={admin(<AdminSvs section="bags" />)} />
          <Route path="/admin/svs/signups" element={admin(<AdminSvs section="signups" />)} />
          <Route path="/admin/svs/appointments" element={admin(<AdminSvs section="appointments" />)} />
          <Route path="/admin/svs/scores" element={admin(<AdminSvs section="scores" />)} />
          <Route path="/admin/roster" element={admin(<Roster />)} />
          <Route path="/admin/groups" element={admin(<Groups />)} />
          <Route path="/admin/capacity" element={admin(<Capacity />)} />
          <Route path="/admin/invitations" element={admin(<Invitations />)} />
          <Route path="/admin/cycles" element={admin(<Cycles />)} />
          <Route path="/admin/members" element={admin(<Members />)} />
          <Route path="/admin/alliances" element={admin(<StateAlliances />)} />
          <Route path="/admin/svs" element={admin(<AdminSvs section="events" />)} />
          <Route path="/admin/content" element={admin(<Content />)} />
          <Route path="/admin/audit" element={admin(<AuditHistory />)} />
          <Route path="/owner" element={<Guard need="owner"><OwnerPage /></Guard>} />
          <Route path="/admin/*" element={<Navigate to="/admin" replace />} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </BrowserRouter>
    </AuthProvider>
  </StrictMode>
);
