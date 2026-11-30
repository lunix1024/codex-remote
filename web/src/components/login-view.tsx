import { useState, type FormEvent } from 'react'
import { AlertCircle, ArrowRight, KeyRound, LoaderCircle, Monitor, SquareTerminal } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Card, CardContent, CardDescription, CardFooter, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Skeleton } from '@/components/ui/skeleton'
import { actions } from '@/lib/controller'
import type { WorkbenchState } from '@/lib/types'

/** 手动输入仅保留于组件内存；自动登录由 controller 完成，口令不回填到此表单。 */
export function LoginView({ state }: { state: WorkbenchState }) {
  const [password, setPassword] = useState('')
  const checking = state.phase === 'loading'
  const busy = checking || state.loginBusy

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!busy && password) void actions.login(password)
  }

  return (
    <div className="flex min-h-svh flex-col bg-muted/35 px-5 text-foreground sm:px-8">
      <header className="mx-auto flex w-full max-w-6xl items-center gap-2.5 py-7 sm:py-9">
        <div className="flex size-9 items-center justify-center rounded-lg bg-primary text-primary-foreground">
          <SquareTerminal className="size-5" aria-hidden="true" />
        </div>
        <span className="text-base font-semibold tracking-tight">Codex <span className="font-normal text-muted-foreground">Remote</span></span>
      </header>

      <main className="flex flex-1 items-center justify-center pb-12 pt-5">
        <div className="w-full max-w-[420px]">
          <div className="mb-7 text-center">
            <p className="mb-3 text-xs font-medium tracking-[0.18em] text-muted-foreground">你的工作，随时继续</p>
            <h1 className="text-balance text-3xl font-semibold tracking-tight sm:text-[34px]">不在电脑前，也能继续。</h1>
          </div>

          <Card className="gap-0 overflow-hidden rounded-xl border-border/80 bg-card py-0 shadow-sm">
            <CardHeader className="gap-2 px-6 pb-6 pt-7 sm:px-7">
              <CardTitle className="text-lg font-semibold tracking-tight">连接你的工作台</CardTitle>
              <CardDescription className="text-sm leading-6">
                {checking ? '正在确认登录状态，请稍候。' : '输入主机上的访问口令，查看进展，继续任务。'}
              </CardDescription>
            </CardHeader>
            <CardContent className="px-6 pb-7 sm:px-7">
              {checking ? (
                <div className="space-y-4" role="status" aria-live="polite">
                  <Skeleton className="h-4 w-20" />
                  <Skeleton className="h-11 w-full rounded-md" />
                  <div className="flex h-11 items-center justify-center gap-2 rounded-md bg-primary/8 text-sm text-primary">
                    <LoaderCircle className="size-4 animate-spin" aria-hidden="true" />
                    正在连接主机
                  </div>
                </div>
              ) : (
                <form onSubmit={submit} className="space-y-5">
                  <div className="space-y-2">
                    <Label htmlFor="login-password" className="text-sm">访问口令</Label>
                    <div className="relative">
                      <KeyRound className="pointer-events-none absolute left-3 top-3.5 size-4 text-muted-foreground" aria-hidden="true" />
                      <Input
                        id="login-password"
                        name="password"
                        type="password"
                        autoComplete="current-password"
                        autoFocus
                        required
                        maxLength={512}
                        value={password}
                        onChange={event => setPassword(event.target.value)}
                        disabled={busy}
                        aria-invalid={Boolean(state.loginError)}
                        aria-describedby={state.loginError ? 'login-error login-help' : 'login-help'}
                        placeholder="输入个人访问口令"
                        className="h-11 bg-background pl-10 text-base sm:text-sm"
                      />
                    </div>
                    <p id="login-help" className="text-xs leading-5 text-muted-foreground">打开主机启动窗口中的完整链接，也可直接登录。</p>
                  </div>
                  {state.loginError && (
                    <div id="login-error" role="alert" className="flex gap-2 rounded-md border border-destructive/20 bg-destructive/5 p-3 text-sm leading-5 text-destructive">
                      <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
                      <span className="min-w-0 break-words">{state.loginError}</span>
                    </div>
                  )}
                  <Button type="submit" className="h-11 w-full gap-2 text-sm" disabled={busy || !password}>
                    {busy ? <LoaderCircle className="size-4 animate-spin" aria-hidden="true" /> : null}
                    {busy ? '正在连接…' : '连接工作台'}
                    {!busy && <ArrowRight className="size-4" aria-hidden="true" />}
                  </Button>
                </form>
              )}
            </CardContent>
            <CardFooter className="justify-center gap-2 border-t bg-muted/35 px-6 py-4 text-xs text-muted-foreground">
              <Monitor className="size-3.5" aria-hidden="true" />
              任务在你的主机上运行
            </CardFooter>
          </Card>
        </div>
      </main>
      <footer className="pb-6 text-center text-xs text-muted-foreground">Codex 桌面与网页，连接同一份工作。</footer>
    </div>
  )
}
