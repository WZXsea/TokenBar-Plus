use std::{
    ffi::c_void,
    mem::{align_of, offset_of, size_of},
    ptr::NonNull,
};

pub(super) const MAX_GRAINS: usize = 5_390;

#[derive(Clone, Copy)]
pub(super) struct Counts {
    pub(super) upper: u16,
    pub(super) lower: u16,
}

impl Counts {
    pub(super) fn total(self) -> usize {
        usize::from(self.upper) + usize::from(self.lower)
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Grain {
    x: f32,
    y: f32,
    radius: f32,
    id: i32,
    is_lower: bool,
}

const _: () = {
    assert!(size_of::<Grain>() == 20 && align_of::<Grain>() == 4);
    assert!(offset_of!(Grain, x) == 0 && offset_of!(Grain, y) == 4);
    assert!(offset_of!(Grain, radius) == 8 && offset_of!(Grain, id) == 12);
    assert!(offset_of!(Grain, is_lower) == 16 && size_of::<bool>() == 1);
};

extern "C" {
    fn WBSandStaticGrains(upper: i32, lower: i32, grains: *mut Grain, capacity: i32) -> i32;
    fn WBSandCreate(upper: i32, lower: i32) -> *mut c_void;
    fn WBSandDestroy(world: *mut c_void);
    fn WBSandTap(world: *mut c_void);
    fn WBSandSetTargetLower(world: *mut c_void, lower: i32);
    fn WBSandStep(world: *mut c_void, seconds: f32) -> bool;
    fn WBSandCopyGrains(world: *const c_void, grains: *mut Grain, capacity: i32) -> i32;
}

pub(super) struct Simulation {
    world: NonNull<c_void>,
    grains: Vec<Grain>,
}

impl Simulation {
    pub(super) fn still(counts: Counts) -> Result<Vec<u8>, String> {
        let mut grains = vec![Grain::default(); counts.total()];
        let copied = unsafe {
            WBSandStaticGrains(
                i32::from(counts.upper),
                i32::from(counts.lower),
                grains.as_mut_ptr(),
                grains.len() as i32,
            )
        };
        encode(&grains, copied, false)
    }

    pub(super) fn new(counts: Counts) -> Result<Self, String> {
        let world = NonNull::new(unsafe { WBSandCreate(counts.upper.into(), counts.lower.into()) })
            .ok_or("无法创建沙漏物理世界。")?;
        Ok(Self {
            world,
            grains: vec![Grain::default(); counts.total()],
        })
    }

    pub(super) fn tap(&mut self) {
        unsafe { WBSandTap(self.world.as_ptr()) };
    }

    pub(super) fn flow(&mut self, lower: u16) {
        unsafe { WBSandSetTargetLower(self.world.as_ptr(), lower.into()) };
    }

    pub(super) fn step(&mut self, seconds: f32) -> bool {
        unsafe { WBSandStep(self.world.as_ptr(), seconds) }
    }

    pub(super) fn frame(&mut self, active: bool) -> Result<Vec<u8>, String> {
        let copied = unsafe {
            WBSandCopyGrains(
                self.world.as_ptr(),
                self.grains.as_mut_ptr(),
                self.grains.len() as i32,
            )
        };
        encode(&self.grains, copied, active)
    }
}

impl Drop for Simulation {
    fn drop(&mut self) {
        unsafe { WBSandDestroy(self.world.as_ptr()) };
    }
}

fn encode(grains: &[Grain], copied: i32, active: bool) -> Result<Vec<u8>, String> {
    if usize::try_from(copied) != Ok(grains.len()) {
        return Err("沙漏粒子数量异常。".into());
    }
    let mut frame = Vec::with_capacity(4 + grains.len() * 16);
    frame.extend([1, u8::from(active)]);
    frame.extend((grains.len() as u16).to_le_bytes());
    for grain in grains {
        frame.extend(grain.x.to_le_bytes());
        frame.extend(grain.y.to_le_bytes());
        frame.extend(grain.radius.to_le_bytes());
        frame.extend((grain.id as u16).to_le_bytes());
        frame.extend([u8::from(grain.is_lower), 0]);
    }
    Ok(frame)
}
