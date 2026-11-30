import { clsx, type ClassValue } from 'clsx'
import { twMerge } from 'tailwind-merge'

/** 统一合并组件变体与调用处样式，避免 Tailwind 类顺序冲突。 */
export function cn(...inputs: ClassValue[]) { return twMerge(clsx(inputs)) }
