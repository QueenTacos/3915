import { useEffect, useState } from "react";
import { supabase } from "./supabase";
import { setStateCaps } from "./svsBag";

export type StateSettings = { state_number: number; max_furnace_level: string; max_troop_building_level: string; version: number };

export function useStateSettings(tick = 0) {
  const [s, setS] = useState<StateSettings | null>(null);
  useEffect(() => {
    supabase.from("core_state_settings").select("state_number,max_furnace_level,max_troop_building_level,version").maybeSingle()
      .then(({ data }) => { if (data) { setStateCaps(data.max_furnace_level); setS(data as StateSettings); } });
  }, [tick]);
  return s;
}
