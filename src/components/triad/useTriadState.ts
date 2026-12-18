import { useCallback, useState } from "react";
import { TriadPillMode } from "./triadTypes";

export interface TriadState {
  leftMode: TriadPillMode;
  rightMode: TriadPillMode;
  setLeftMode: (mode: TriadPillMode) => void;
  setRightMode: (mode: TriadPillMode) => void;
  toggleLeftExpanded: () => void;
  toggleRightExpanded: () => void;
}

export function useTriadState(): TriadState {
  const [leftMode, setLeftMode] = useState<TriadPillMode>("collapsed");
  const [rightMode, setRightMode] = useState<TriadPillMode>("collapsed");

  const toggleLeftExpanded = useCallback(() => {
    setLeftMode((prev) => (prev === "expanded" ? "collapsed" : "expanded"));
  }, []);

  const toggleRightExpanded = useCallback(() => {
    setRightMode((prev) => (prev === "expanded" ? "collapsed" : "expanded"));
  }, []);

  return {
    leftMode,
    rightMode,
    setLeftMode,
    setRightMode,
    toggleLeftExpanded,
    toggleRightExpanded,
  };
}
