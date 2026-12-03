package org.springframework.samples.petclinic.service.clinicService;

import jakarta.persistence.EntityManager;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.samples.petclinic.model.PetType;
import org.springframework.transaction.annotation.Transactional;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * <p> Integration test using the jpa profile.
 *
 * @author Rod Johnson
 * @author Sam Brannen
 * @author Michael Isvy
 * @see AbstractClinicServiceTests AbstractClinicServiceTests for more details. </p>
 */

@SpringBootTest
@ActiveProfiles({"jpa", "hsqldb"})
class ClinicServiceJpaTests extends AbstractClinicServiceTests {

    @Autowired
    EntityManager entityManager;

    @Test
    @Transactional
    void shouldAssignIdToSavedPetType() {
        PetType petType = new PetType();
        petType.setName("hamster");

        clinicService.savePetType(petType);
        entityManager.flush();
        entityManager.clear();

        assertThat(petType.getId()).isNotNull().isPositive();
        assertThat(clinicService.findPetTypeById(petType.getId()).getName()).isEqualTo("hamster");
    }

    @Override
    void clearCache() {
        entityManager.clear();
    }
}
