//! Which buffer of a texture may be drawn into.
//!
//! No GL and no locking here, so the rules can be tested on their own.
//!
//! The engine may hold a buffer after a newer one is published, and it says
//! when it has let go.  A buffer is written again only after that.  When none
//! is left the frame stays in the render target and is presented when the
//! engine lets one go, so neither side waits for the other.

pub const MAX_SLOTS: usize = 4;

#[derive(Default, Clone, Copy, Debug)]
struct Slot {
    /// Times handed to the engine and not yet released.
    held: u32,
    writing: bool,
}

#[derive(Default, Debug)]
pub struct Pool {
    slots: Vec<Slot>,
    /// Finished, and not yet asked for by the engine.
    ready: Option<usize>,
    /// The one the engine was last given.
    current: Option<usize>,
    /// A frame is waiting in the render target for a buffer.
    starved: bool,
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Acquired {
    /// Draw into this one.
    Slot(usize),
    /// Allocate this one first, then draw into it.
    New(usize),
    /// None is free.  `release` says when to try again.
    Starved,
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub struct Taken {
    pub slot: usize,
    /// The first hand-over of this content, so its fence is still to be waited.
    pub fresh: bool,
}

#[derive(Debug, PartialEq, Eq, Clone, Copy, Default)]
pub struct Released {
    /// The engine holds this buffer no more.
    pub idle: bool,
    /// A frame was waiting for a buffer: present it now.
    pub present: bool,
}

impl Pool {
    fn is_free(&self, i: usize) -> bool {
        let s = &self.slots[i];
        s.held == 0 && !s.writing && self.ready != Some(i) && self.current != Some(i)
    }

    /// `gpu_done` tells whether the GPU has finished reading a released buffer.
    pub fn acquire(&mut self, mut gpu_done: impl FnMut(usize) -> bool) -> Acquired {
        let free = (0..self.slots.len()).find(|&i| self.is_free(i) && gpu_done(i));
        let got = match free {
            Some(i) => Acquired::Slot(i),
            None if self.slots.len() < MAX_SLOTS => {
                self.slots.push(Slot::default());
                Acquired::New(self.slots.len() - 1)
            }
            // Released but still read by the GPU: no release will follow, so
            // writing behind that read, in order on the GPU, is the way out.
            None => match (0..self.slots.len()).find(|&i| self.is_free(i)) {
                Some(i) => Acquired::Slot(i),
                None => Acquired::Starved,
            },
        };
        match got {
            Acquired::Slot(i) | Acquired::New(i) => {
                self.slots[i].writing = true;
                self.starved = false;
            }
            Acquired::Starved => self.starved = true,
        }
        got
    }

    /// The buffer from `acquire` holds a finished frame.
    pub fn publish(&mut self, i: usize) {
        self.slots[i].writing = false;
        // A ready frame the engine never asked for is replaced, and is free.
        self.ready = Some(i);
    }

    /// The buffer from `acquire` was not drawn after all.
    pub fn abandon(&mut self, i: usize) {
        self.slots[i].writing = false;
    }

    /// The engine asks for the current frame.
    pub fn take(&mut self) -> Option<Taken> {
        let fresh = self.ready.is_some();
        if let Some(i) = self.ready.take() {
            self.current = Some(i);
        }
        let slot = self.current?;
        self.slots[slot].held += 1;
        Some(Taken { slot, fresh })
    }

    /// The engine gives one hand-over back.
    pub fn release(&mut self, i: usize) -> Released {
        let s = &mut self.slots[i];
        s.held = s.held.saturating_sub(1);
        if s.held != 0 {
            return Released::default();
        }
        let present = self.starved && self.is_free(i);
        if present {
            self.starved = false;
        }
        Released {
            idle: true,
            present,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn draw(p: &mut Pool) -> usize {
        match p.acquire(|_| true) {
            Acquired::Slot(i) | Acquired::New(i) => {
                p.publish(i);
                i
            }
            Acquired::Starved => panic!("starved"),
        }
    }

    #[test]
    fn nothing_to_take_before_the_first_frame() {
        assert_eq!(Pool::default().take(), None);
    }

    #[test]
    fn a_held_buffer_is_never_written() {
        let mut p = Pool::default();
        draw(&mut p);
        let held = p.take().unwrap().slot;
        for _ in 0..50 {
            assert_ne!(draw(&mut p), held);
        }
    }

    #[test]
    fn frames_nobody_asks_for_reuse_two_buffers() {
        let mut p = Pool::default();
        for _ in 0..50 {
            draw(&mut p);
        }
        assert_eq!(p.slots.len(), 2);
    }

    #[test]
    fn a_repaint_gets_the_same_frame_and_its_own_release() {
        let mut p = Pool::default();
        draw(&mut p);
        let a = p.take().unwrap();
        let b = p.take().unwrap();
        assert!(a.fresh && !b.fresh);
        assert_eq!(a.slot, b.slot);
        assert!(!p.release(a.slot).idle);
        assert!(p.release(b.slot).idle);
        // Still what the engine shows, so still not to be written.
        assert_ne!(draw(&mut p), a.slot);
    }

    #[test]
    fn a_starved_frame_is_presented_on_release() {
        let mut p = Pool::default();
        let mut held = Vec::new();
        for _ in 0..MAX_SLOTS {
            draw(&mut p);
            held.push(p.take().unwrap().slot);
        }
        assert_eq!(p.acquire(|_| true), Acquired::Starved);
        assert_eq!(
            p.release(held[0]),
            Released {
                idle: true,
                present: true
            }
        );
        assert_eq!(p.acquire(|_| true), Acquired::Slot(held[0]));
    }

    #[test]
    fn releasing_the_shown_buffer_does_not_end_starvation() {
        let mut p = Pool::default();
        let mut held = Vec::new();
        for _ in 0..MAX_SLOTS {
            draw(&mut p);
            held.push(p.take().unwrap().slot);
        }
        assert_eq!(p.acquire(|_| true), Acquired::Starved);
        assert!(!p.release(held[MAX_SLOTS - 1]).present);
        assert!(p.release(held[1]).present);
    }

    #[test]
    fn a_buffer_the_gpu_still_reads_is_the_last_choice() {
        let mut p = Pool::default();
        draw(&mut p);
        let a = p.take().unwrap().slot;
        draw(&mut p);
        p.take().unwrap();
        p.release(a);
        assert!(matches!(p.acquire(|i| i != a), Acquired::New(_)));
    }

    /// Any order of draws, takes and releases keeps the engine's buffers whole.
    #[test]
    fn random_interleaving() {
        let mut p = Pool::default();
        let mut held: Vec<usize> = Vec::new();
        let mut x: u32 = 12345;
        for _ in 0..200_000 {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            match x % 3 {
                0 => match p.acquire(|_| x & 8 == 0) {
                    Acquired::Slot(i) | Acquired::New(i) => {
                        assert!(!held.contains(&i), "wrote a buffer the engine holds");
                        p.publish(i);
                    }
                    Acquired::Starved => assert!(!held.is_empty()),
                },
                1 if held.len() < 6 => held.extend(p.take().map(|t| t.slot)),
                _ if !held.is_empty() => {
                    let i = held.swap_remove(x as usize / 7 % held.len());
                    p.release(i);
                }
                _ => {}
            }
        }
    }
}
